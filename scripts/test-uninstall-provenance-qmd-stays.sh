#!/usr/bin/env bash
# shellcheck disable=SC2034 # the CASE_* values and lib are read by run_uninstall in the sourced fixture
# test-uninstall-provenance-qmd-stays.sh -- the RED42 cases (what an old install record, a moved pin, a tag, a stash and INDEX_PATH do to a removal).
# Promise: uninstall never offers to delete a user's own qmd clone or their commits, asks about himmel's clone after a pin update, and keeps every folder INDEX_PATH leads into.
# feature: install
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"

# shellcheck source=lib/tests/testlib-uninstall-provenance.sh
# shellcheck disable=SC1091
. "$here/lib/tests/testlib-uninstall-provenance.sh"

echo "==== RED42: the clone qmd_install makes, and what keeps it ===="
_args42=(--purge-state --skip-tasks --skip-plugins --skip-hooks)
_has42() { printf '%s\n' "$1" | grep -c -F -- "$2"; }
_mark42() { git -C "$CASE_QMD_FORK_DIR" config --local --get himmel.created 2>/dev/null || echo none; }
_commit42() {
  printf '%s\n' "$1" > "$CASE_DIR/src/tracked.txt"
  git -C "$CASE_DIR/src" add -A
  git -C "$CASE_DIR/src" commit -q -m "$1"
  git -C "$CASE_DIR/src" push -q "$CASE_DIR/origin.git" HEAD:refs/heads/main
  PIN42="$(git -C "$CASE_DIR/src" rev-parse HEAD)"
}
_in42() (
  export QMD_FORK_DIR="$CASE_QMD_FORK_DIR" BUN_INSTALL="$CASE_BUN_INSTALL"
  export QMD_FORK_REPO="file://$CASE_DIR/origin.git" QMD_FORK_REF="$PIN42"
  # shellcheck disable=SC1091
  . "$lib/qmd-bin.sh"
  # shellcheck disable=SC2329 # qmd_install calls it
  bun() { :; }
  # shellcheck disable=SC2329 # qmd_install calls it
  _qmd_sqlite_binding_ok() { return 0; }
  # shellcheck disable=SC2329 # qmd_install calls it
  qmd_cmd() { echo "qmd 2.6.3"; }
  "$@"
)
_record42() {
  local rc
  prov_begin --writer install.sh -- "seed-42" >/dev/null
  qmd_install >/dev/null 2>&1; rc=$?
  prov_end ok >/dev/null
  return "$rc"
}
_install42() { _in42 _record42; }
_seed42() {
  new_case "$1"
  CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
  CASE_BUN_INSTALL="$CASE_DIR/bun"
  git init -q "$CASE_DIR/src"
  git -C "$CASE_DIR/src" config user.email test@example.invalid
  git -C "$CASE_DIR/src" config user.name "Test"
  git init -q --bare "$CASE_DIR/origin.git"
  mkdir -p "$CASE_DIR/src/bin"
  cat > "$CASE_DIR/src/bin/qmd" <<'QMD'
#!/bin/sh
echo "search $1"
QMD
  chmod +x "$CASE_DIR/src/bin/qmd"
  _commit42 one
  git -C "$CASE_DIR/src" tag off-branch "$(git -C "$CASE_DIR/src" commit-tree 'HEAD^{tree}' -p HEAD -m side)"
  git -C "$CASE_DIR/src" push -q "$CASE_DIR/origin.git" refs/tags/off-branch
  _install42; check "RED42 $1: seeded by qmd_install" "$?" "0"
  git -C "$CASE_QMD_FORK_DIR" config user.email test@example.invalid
  git -C "$CASE_QMD_FORK_DIR" config user.name "Test"
}
_stays42() {
  check "RED42 $1: exit status" "$rc42" "0"
  check "RED42 $1: never asked" "$(_red38_asked "$out42")" "0"
  check "RED42 $1: stays" "$(_red38_there)" "yes"
}

_seed42 own
mv "$CASE_QMD_FORK_DIR" "$CASE_DIR/deleted-by-hand"
git clone -q --no-tags -b main "file://$CASE_DIR/origin.git" "$CASE_QMD_FORK_DIR"
out42=$(run_uninstall --yes "${_args42[@]}"); rc42=$?
_stays42 "old record, the user's own clone"
check "RED42 old record, the user's own clone: gets no mark" "$(_mark42)" "none"
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
_stays42 "the user's own clone, next purge"

_seed42 tag
git -C "$CASE_QMD_FORK_DIR" tag mine "$(git -C "$CASE_QMD_FORK_DIR" commit-tree 'HEAD^{tree}' -p HEAD -m mine)"
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
_stays42 "a commit only on a tag"
check "RED42 a commit only on a tag: the tag is named" \
  "$(_has42 "$out42" "kept: $CASE_QMD_FORK_DIR (user-modified: tag mine has a commit that is on no remote branch)")" "1"

_seed42 stash
printf 'stashed work\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
git -C "$CASE_QMD_FORK_DIR" stash push -q -m mine
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
_stays42 "a stash"
check "RED42 a stash: named with its reason" "$(_has42 "$out42" "kept: $CASE_QMD_FORK_DIR (user-modified: a git stash)")" "1"

_seed42 normal
check "RED42 normal clone: carries no tag of the project" "$(git -C "$CASE_QMD_FORK_DIR" tag)" ""
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
check "RED42 normal clone: exit status" "$rc42" "0"
check "RED42 normal clone: the footprint says it may ask" "$(_has42 "$out42" "MAY ASK  $CASE_QMD_FORK_DIR — ")" "1"
check "RED42 normal clone: asked once" "$(_red38_asked "$out42")" "1"
check "RED42 normal clone: a y removes it" "$(_red38_there)" "no"

echo "==== RED42: INDEX_PATH leads into a folder that uninstall removes ===="
_index42() { mkdir -p "$(dirname "$1")"; printf 'the user index\n' > "$1"; }
_same42() { [ "$(cat "$1" 2>/dev/null)" = "the user index" ] && echo same || echo differs; } # read-sink-ok: every caller passes a path this suite made

new_case no-index
mkdir -p "$HOME/.claude/himmel"
out42=$(unset INDEX_PATH; run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 INDEX_PATH unset: exit status" "$rc42" "0"
check "RED42 INDEX_PATH unset: the cache folder goes" "$([ -e "$HOME/.claude/himmel" ] && echo left || echo gone)" "gone"
check "RED42 INDEX_PATH unset: no folder is said to hold an index" "$(_has42 "$out42" "INDEX_PATH leads into it")" "0"

new_case cache
_index42 "$HOME/.claude/himmel/index.sqlite"
out42=$(INDEX_PATH="$HOME/.claude/himmel/index.sqlite" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 index in the cache folder: exit status" "$rc42" "0"
check "RED42 index in the cache folder: the index is untouched" "$(_same42 "$HOME/.claude/himmel/index.sqlite")" "same"
check "RED42 index in the cache folder: the folder is named with its reason" \
  "$(_has42 "$out42" "kept: $HOME/.claude/himmel (INDEX_PATH leads into it")" "1"
check "RED42 index in the cache folder: the run goes on to its end" "$(_has42 "$out42" "Uninstall complete.")" "1"

new_case channel
_index42 "$HOME/.claude/channels/telegram/data/my.db"
ln -s "$HOME/.claude/channels/telegram/data/my.db" "$CASE_DIR/by-another-name"
mkdir -p "$HOME/.claude/handover/bridge" "$HOME/.claude/himmel"
out42=$(INDEX_PATH="$CASE_DIR/by-another-name" run_uninstall --yes "${_args42[@]}"); rc42=$?
check "RED42 index in the telegram folder: exit status" "$rc42" "0"
check "RED42 index in the telegram folder: the index is untouched" "$(_same42 "$HOME/.claude/channels/telegram/data/my.db")" "same"
check "RED42 index in the telegram folder: the folder is named with its reason" \
  "$(_has42 "$out42" "kept: $HOME/.claude/channels/telegram (INDEX_PATH leads into it")" "1"
check "RED42 index in the telegram folder: the other folders still go" \
  "$([ -e "$HOME/.claude/handover/bridge" ] || [ -e "$HOME/.claude/himmel" ] && echo left || echo gone)" "gone"

new_case loop
mkdir -p "$HOME/.claude/himmel"
ln -s "$CASE_DIR/loop-b" "$CASE_DIR/loop-a"
ln -s "$CASE_DIR/loop-a" "$CASE_DIR/loop-b"
out42=$(INDEX_PATH="$CASE_DIR/loop-a" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 INDEX_PATH is a link loop: exit status" "$rc42" "0"
check "RED42 INDEX_PATH is a link loop: the folder stays" "$([ -d "$HOME/.claude/himmel" ] && echo yes || echo no)" "yes"
check "RED42 INDEX_PATH is a link loop: the reason is the true one" \
  "$(_has42 "$out42" "kept: $HOME/.claude/himmel (could not be searched for an index")" "1"

new_case newline-folder
_nl42="$HOME/.claude/himmel/two"$'\n'"lines/index.sqlite"
_index42 "$_nl42"
out42=$(INDEX_PATH="$_nl42" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 index under a folder with a newline: exit status" "$rc42" "0"
check "RED42 index under a folder with a newline: the index is untouched" "$(_same42 "$_nl42")" "same"

new_case newline-link
_index42 "$HOME/.claude/himmel/index.sqlite"
ln -s "$HOME/.claude/himmel" "$CASE_DIR/alias"$'\n'
ln -s "$CASE_DIR/alias"$'\n' "$CASE_DIR/link"
out42=$(INDEX_PATH="$CASE_DIR/link/index.sqlite" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 link target ending in a newline: exit status" "$rc42" "0"
check "RED42 link target ending in a newline: the index is untouched" "$(_same42 "$HOME/.claude/himmel/index.sqlite")" "same"

new_case lost-link
_lost42="$HOME/.himmel/state/config-audit/backups/two"$'\n'"lines/index.sqlite"
_index42 "$_lost42"
_reg42="$HOME/.himmel/registry"
ln -s "$_lost42" "$_reg42"
out42=$(INDEX_PATH="$_reg42" HIMMEL_OBSERVABILITY_CONFIG="$_reg42" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 the index path's link is removed on the way: exit status" "$rc42" "0"
check "RED42 a link on the index path that cannot be followed stays" "$([ -L "$_reg42" ] && echo left || echo gone)" "left"
check "RED42 the index path's link is removed on the way: the index is untouched" "$(_same42 "$_lost42")" "same"
check "RED42 the index path's link is removed on the way: the folder is still named unsearched" \
  "$(_has42 "$out42" "kept: $HOME/.himmel/state/config-audit/backups (could not be searched for an index")" "1"

echo "==== RED43: every other step that deletes also leaves the index alone ===="
_run43() { run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks "$@"; }

new_case single-file-registry
_index42 "$HOME/.himmel/registry.sqlite"
out42=$(INDEX_PATH="$HOME/.himmel/registry.sqlite" HIMMEL_OBSERVABILITY_CONFIG="$HOME/.himmel/registry.sqlite" _run43); rc42=$?
check "RED43 index at the observability registry: exit status" "$rc42" "0"
check "RED43 index at the observability registry: the index is untouched" "$(_same42 "$HOME/.himmel/registry.sqlite")" "same"

new_case single-file-config
_index42 "$HOME/.himmel/himmel.conf"
out42=$(INDEX_PATH="$HOME/.himmel/himmel.conf" _run43 --purge-state); rc42=$?
check "RED43 index at a config file: exit status" "$rc42" "0"
check "RED43 index at a config file: the index is untouched" "$(_same42 "$HOME/.himmel/himmel.conf")" "same"

new_case own-file
_index42 "$HOME/.himmel/cache/bank-monitor.state"
ln -s "$HOME/.himmel/cache/bank-monitor.state" "$CASE_DIR/by-another-name"
out42=$(INDEX_PATH="$CASE_DIR/by-another-name" _run43); rc42=$?
check "RED43 index at a leftover file: exit status" "$rc42" "0"
check "RED43 index at a leftover file: still reached by its path" "$(_same42 "$CASE_DIR/by-another-name")" "same"

new_case audit-prune
_old43="$HOME/.himmel/state/config-audit/backups/20000101T000000Z-0000"
_index42 "$_old43/index.sqlite"
touch -t 200001010000 "$_old43"
printf 'A=1\n' > "$HOME/.himmel/himmel.conf"
out42=$(INDEX_PATH="$_old43/index.sqlite" _run43 --purge-state); rc42=$?
check "RED43 index in an old audit backup: exit status" "$rc42" "0"
check "RED43 index in an old audit backup: the index is untouched" "$(_same42 "$_old43/index.sqlite")" "same"

new_case dot-dot
mkdir -p "$HOME/.claude/himmel" "$HOME/.claude/other"
_index42 "$HOME/.claude/other/index.sqlite"
_via43="$HOME/.claude/himmel/../other/index.sqlite"
out42=$(INDEX_PATH="$_via43" _run43); rc42=$?
check "RED43 index reached through ..: exit status" "$rc42" "0"
check "RED43 index reached through ..: still reached by its path" "$(_same42 "$_via43")" "same"

for _c in cache xdg project; do
  new_case "unset-$_c"
  _index42 "$HOME/.claude/himmel/real.sqlite"
  _xdg43="$HOME/.cache"
  case "$_c" in
    xdg) _xdg43="$HOME/xdg"; _at43="$_xdg43/qmd/index.sqlite" ;;
    cache) _at43="$HOME/.cache/qmd/index.sqlite" ;;
    project) _at43="$CASE_DIR/cwd/.qmd/index.sqlite" ;;
  esac
  mkdir -p "$(dirname "$_at43")"
  ln -s "$HOME/.claude/himmel/real.sqlite" "$_at43"
  out42=$(unset INDEX_PATH; XDG_CACHE_HOME="$_xdg43" _run43); rc42=$?
  check "RED43 INDEX_PATH unset, default index ($_c): exit status" "$rc42" "0"
  check "RED43 INDEX_PATH unset, default index ($_c): still reached by its path" "$(_same42 "$_at43")" "same"
done

new_case skill-cache
_index42 "$HOME/.himmel/cache/agy-skills/index.sqlite"
out42=$(INDEX_PATH="$HOME/.himmel/cache/agy-skills/index.sqlite" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc42=$?
check "RED42 index in the skill cache: exit status" "$rc42" "0"
check "RED42 index in the skill cache: the index is untouched" "$(_same42 "$HOME/.himmel/cache/agy-skills/index.sqlite")" "same"

new_case linked-folder
mkdir -p "$HOME/.claude/himmel" "$HOME/.claude/qmd-cadence"
_index42 "$HOME/.claude/himmel/search.db"
ln -s "$HOME/.claude/himmel" "$HOME/.claude/qmd-cadence/data"
out42=$(INDEX_PATH="$HOME/.claude/qmd-cadence/data/search.db" run_uninstall --yes --skip-plugins --skip-hooks); rc42=$?
check "RED42 index behind a folder link: exit status" "$rc42" "0"
check "RED42 index behind a folder link: still reached by its path" "$(_same42 "$HOME/.claude/qmd-cadence/data/search.db")" "same"

echo "==== RED43: linked folders, the audit folder, the search tool link and an empty folder ===="
_left42() { [ -L "$1" ] && echo left || echo gone; }
_out43="$(mktemp -d /tmp/uninstall-prov-out.XXXXXX)" || exit 1
for _c in telegram bridge cadence cache; do
  new_case "linked-$_c"
  _dl43="$_out43/set-elsewhere-$_c"
  _index42 "$_out43/real-elsewhere-$_c/my.db"
  ln -s "$_out43/real-elsewhere-$_c" "$_dl43"
  case "$_c" in
    telegram) CASE_TG_DIR="$_dl43" ;;
    bridge) CASE_BRIDGE_DIR="$_dl43" ;;
    cadence) export QMD_CADENCE_BAT_DIR="$_dl43" ;;
    cache) CASE_CACHE_DIR="$_dl43" ;;
  esac
  out42=$(INDEX_PATH="$_dl43/my.db" run_uninstall --yes --purge-state --skip-plugins --skip-hooks); rc42=$?
  unset CASE_TG_DIR CASE_BRIDGE_DIR CASE_CACHE_DIR QMD_CADENCE_BAT_DIR
  [ "$rc42" = 0 ] || printf '%s\n' "$out42" | grep -E 'ERROR|refus' >&2
  check "RED43 linked $_c folder on the index path: exit status" "$rc42" "0"
  check "RED43 linked $_c folder on the index path: the link stays" "$(_left42 "$_dl43")" "left"
  check "RED43 linked $_c folder on the index path: kept for the index" \
    "$(_has42 "$out42" "kept: $_dl43 (INDEX_PATH leads into it")" "1"
done
rm -rf -- "$_out43"

new_case audit-elsewhere
_old43="$CASE_DIR/audit/backups/20000101T000000Z-0000"
_index42 "$_old43/index.sqlite"
touch -t 200001010000 "$_old43"
printf 'A=1\n' > "$HOME/.himmel/himmel.conf"
out42=$(HIMMEL_CONFIG_AUDIT_DIR="$CASE_DIR/audit" INDEX_PATH="$_old43/index.sqlite" _run43 --purge-state); rc42=$?
check "RED43 index in an audit folder set elsewhere: exit status" "$rc42" "0"
check "RED43 index in an audit folder set elsewhere: the index is untouched" "$(_same42 "$_old43/index.sqlite")" "same"

new_case default-with-env
_index42 "$HOME/.claude/himmel/real.sqlite"
mkdir -p "$CASE_DIR/cwd/.qmd"
ln -s "$HOME/.claude/himmel/real.sqlite" "$CASE_DIR/cwd/.qmd/index.sqlite"
out42=$(INDEX_PATH="$CASE_DIR/other.db" _run43); rc42=$?
check "RED43 project index with INDEX_PATH set elsewhere: exit status" "$rc42" "0"
check "RED43 project index with INDEX_PATH set elsewhere: still reached" "$(_same42 "$CASE_DIR/cwd/.qmd/index.sqlite")" "same"

new_case reindex-db
_index42 "$HOME/.claude/himmel/reindex.db"
out42=$(unset INDEX_PATH; QMD_INDEX_PATH="$HOME/.claude/himmel/reindex.db" _run43); rc42=$?
check "RED43 the reindex job's database (QMD_INDEX_PATH): exit status" "$rc42" "0"
check "RED43 the reindex job's database (QMD_INDEX_PATH): untouched" "$(_same42 "$HOME/.claude/himmel/reindex.db")" "same"

new_case empty-folder
mkdir -p "$HOME/.himmel/cache"
out42=$(INDEX_PATH="$HOME/.himmel/cache/later.sqlite" _run43); rc42=$?
check "RED43 empty folder the index will be made in: exit status" "$rc42" "0"
check "RED43 empty folder the index will be made in: stays" "$([ -d "$HOME/.himmel/cache" ] && echo yes || echo no)" "yes"

_seed42 tool-link
_tl43="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
check "RED43 search tool link: seeded" "$(_left42 "$_tl43")" "left"
mv "$CASE_QMD_FORK_DIR" "$CASE_DIR/deleted-by-hand"
out42=$(INDEX_PATH="$_tl43/index.sqlite" run_uninstall --yes "${_args42[@]}"); rc42=$?
check "RED43 search tool link on the index path: exit status" "$rc42" "0"
check "RED43 search tool link on the index path: stays" "$(_left42 "$_tl43")" "left"

echo "==== RED42: a moved pin is himmel's, a stamp the user changed is not ===="
_seed42 pin
_commit42 two
_install42; check "RED42 moved pin: the update succeeds" "$?" "0"
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
check "RED42 moved pin: exit status" "$rc42" "0"
check "RED42 moved pin: asked once" "$(_red38_asked "$out42")" "1"
check "RED42 moved pin: a y removes the checkout" "$(_red38_there)" "no"

for _c in text commit; do
  _seed42 "stamp-$_c"
  if [ "$_c" = text ]; then
    printf 'mine\n' > "$CASE_QMD_FORK_DIR/.himmel-build-ok"
  else
    git -C "$CASE_QMD_FORK_DIR" commit -q --allow-empty -m "local commit"
    git -C "$CASE_QMD_FORK_DIR" rev-parse HEAD > "$CASE_QMD_FORK_DIR/.himmel-build-ok"
  fi
  out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
  _stays42 "stamp changed by the user ($_c)"
  check "RED42 stamp changed by the user ($_c): named with its reason" \
    "$(_has42 "$out42" "kept: $CASE_QMD_FORK_DIR/.himmel-build-ok (user-modified)")" "1"
  check "RED42 stamp changed by the user ($_c): gets no mark" "$(_mark42)" "none"
done

echo "==== RED42: the qmd command goes and comes with the search tool ===="
_cmd42() { [ -x "$HOME/.local/bin/qmd" ] && echo there || echo gone; }
_wired42() {
  eval "$(sed -n '/^wire_qmd_core() {/,/^}/p' "$repo_root/scripts/adopt.sh")"
  DRY_RUN=0 HIMMEL_ROOT="$CASE_DIR/no-himmel" wire_qmd_core >/dev/null 2>&1
}
_wire42() { _in42 _wired42; }
_seed42 said
out42=$(run_uninstall --yes "${_args42[@]}"); rc42=$?
_stays42 "--yes"
check "RED42 --yes: the footprint says KEEP" "$(_has42 "$out42" "KEEP    $CASE_QMD_FORK_DIR — ")" "1"
out42=$(run_uninstall_ask n "${_args42[@]}")
check "RED42 a no: the question was asked" "$(_red38_asked "$out42")" "1"
check "RED42 a no: the qmd command works" "$("$HOME/.local/bin/qmd" --version)" "search --version"
check "RED42 a no: the kept command is named" "$(_has42 "$out42" "kept: $HOME/.local/bin/qmd — the command of the search tool")" "1"
check "RED42 a no: no line about a plugin file nothing records" "$(_has42 "$out42" "qmd plugin stub himmel patched")" "0"
rm -f "$HOME/.local/bin/qmd"
_wire42
check "RED42 install again: a missing qmd command works again" "$("$HOME/.local/bin/qmd" --version)" "search --version"
printf '#!/bin/sh\necho mine\n' > "$HOME/.local/bin/qmd"
_wire42
check "RED42 install again: the user's own qmd is untouched" "$(sed -n 2p "$HOME/.local/bin/qmd")" "echo mine"
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
check "RED42 the user's own qmd: stays after a y" "$(sed -n 2p "$HOME/.local/bin/qmd")" "echo mine"

_seed42 yes
out42=$(run_uninstall_ask y "${_args42[@]}"); rc42=$?
check "RED42 a y: the checkout goes" "$(_red38_there)" "no"
check "RED42 a y: the qmd command goes with it" "$(_cmd42)" "gone"

_seed42 halted
seed_modified_unit "$CASE_DIR/cwd/scripts/red42.sh"
out42=$(run_uninstall --yes --ask-search-tool "${_args42[@]}"); rc42=$?
check "RED42 halted: exit status" "$rc42" "2"
check "RED42 halted: the printed command asks again" "$(_has42 "$out42" "--yes --purge-state --ask-search-tool")" "1"
unset out42 rc42 _c _args42 PIN42

uninstall_prov_finish
