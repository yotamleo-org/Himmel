#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2034 # SC2016: the RED35 fixtures write literal shell text into scratch launchers; the CASE_QMD_* values are read by run_uninstall in the sourced fixture
# test-uninstall-provenance-qmd.sh -- the RED20-RED37 cases (the qmd fork checkout and collection).
# One of four files (test-uninstall-provenance.sh, -qmd, -legacy, -tty-block) split from one 525 s
# suite so no CI shard is bounded by it. The shared fixture is
# scripts/lib/tests/testlib-uninstall-provenance.sh; each piece ends with its own real-ledger tripwire.
# jq-only. Usage: bash scripts/test-uninstall-provenance-qmd.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"

# shellcheck source=lib/tests/testlib-uninstall-provenance.sh
# shellcheck disable=SC1091
. "$here/lib/tests/testlib-uninstall-provenance.sh"

run_uninstall_ask() {
  local RUN_TTY_ANSWER="y"$'\n'"$1"
  shift
  run_uninstall "$@"
}
KEPT_INDEX='kept: qmd-vault (your search index is never changed)'

echo "==== RED20 (slice3): install-created qmd kept by default and under --yes, removed after a y; index and stub never touched ===="
new_case red20a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
STAMP20A="$CASE_QMD_FORK_DIR/.himmel-build-ok"; printf 'ok\n' > "$STAMP20A"
GLOBAL_DIR20A="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR20A")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR20A"
STUB20A="$CASE_DIR/stub-qmd-20a"; printf 'patched stub\n' > "$STUB20A"
cp "$STUB20A" "$SUITE_TMP/red20a-stub-before"
printf 'orig stub\n' > "$SUITE_TMP/red20a-stub-pre"
( prov_begin --writer install.sh -- seed-red20a >/dev/null
  prov_record create file "$STAMP20A" --pre-absent --post-file "$STAMP20A" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record create symlink "$GLOBAL_DIR20A" --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record register collection - --unit qmd-vault --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record replace file "$STUB20A" --pre-file "$SUITE_TMP/red20a-stub-pre" --backup --post-file "$STUB20A" \
    --scope machine --class code --row qmd-fork --writer fix-qmd-stub.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out20a=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc20a=$?
check "RED20a: uninstall exit status" "$rc20a" "0"
check "RED20a: default run keeps the fork checkout dir" "$([ -d "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED20a: default run keeps the build stamp byte-identical" "$(cat "$STAMP20A" 2>/dev/null)" "ok"
check "RED20a: default run keeps the global symlink pointed at the fork dir" \
  "$(readlink "$GLOBAL_DIR20A" 2>/dev/null)" "$CASE_QMD_FORK_DIR"
check "RED20a: default run never calls qmd collection remove" \
  "$(grep -c 'collection remove' "$CASE_DIR/qmd.log" 2>/dev/null || echo 0)" "0"
check "RED20a: the collection is named as kept" "$(printf '%s\n' "$out20a" | grep -c -F "$KEPT_INDEX")" "1"
check "RED20a: the ledger records the collection as kept" \
  "$(jq -r 'select(.op=="kept" and .unit=="qmd-vault") | .reason' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl")" "index-never-changed"
check "RED20a: default run keeps the stub byte-identical" "$(cat "$STUB20A")" "$(cat "$SUITE_TMP/red20a-stub-before")"
check "RED20a: stub kept line printed" \
  "$(printf '%s\n' "$out20a" | grep -c 'qmd plugin stub himmel patched')" "1"

new_case red20b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
STAMP20B="$CASE_QMD_FORK_DIR/.himmel-build-ok"
GLOBAL_DIR20B="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR20B")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR20B"
STUB20B="$CASE_DIR/stub-qmd-20b"; printf 'patched stub\n' > "$STUB20B"
CASE_QMD_COLLECTION_PATH="$CASE_QMD_FORK_DIR"
cp "$STUB20B" "$SUITE_TMP/red20b-stub-before"
printf 'orig stub\n' > "$SUITE_TMP/red20b-stub-pre"
( prov_begin --writer install.sh -- seed-red20b >/dev/null
  prov_record create file "$STAMP20B" --pre-absent --post-file "$STAMP20B" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record create symlink "$GLOBAL_DIR20B" --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record register collection - --unit qmd-vault --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record replace file "$STUB20B" --pre-file "$SUITE_TMP/red20b-stub-pre" --backup --post-file "$STUB20B" \
    --scope machine --class code --row qmd-fork --writer fix-qmd-stub.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out20b=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc20b=$?
check "RED20b: uninstall exit status" "$rc20b" "0"
check "RED20b: --purge-state --yes keeps the fork checkout dir" "$([ -d "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED20b: the kept checkout is named" \
  "$(printf '%s\n' "$out20b" | grep -c -F "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "1"
check "RED20b: the report counts it as skipped" \
  "$(printf '%s\n' "$out20b" | grep -c 'skipped .*not-confirmed 1')" "1"
check "RED20b: a kept checkout keeps its global symlink" "$(readlink "$GLOBAL_DIR20B" 2>/dev/null)" "$CASE_QMD_FORK_DIR"
check "RED20b: the kept symlink is named" "$(printf '%s\n' "$out20b" | grep -c -F "kept: $GLOBAL_DIR20B (")" "1"
check "RED20b: --purge-state never calls qmd collection remove" \
  "$(cat "$CASE_DIR/qmd.log" 2>/dev/null | grep -c 'collection remove')" "0"
check "RED20b: the collection is named as kept" "$(printf '%s\n' "$out20b" | grep -c -F "$KEPT_INDEX")" "1"
check "RED20b: --purge-state STILL never touches the stub" "$(cat "$STUB20B")" "$(cat "$SUITE_TMP/red20b-stub-before")"
check "RED20b: stub kept line still printed under --purge-state" \
  "$(printf '%s\n' "$out20b" | grep -c 'qmd plugin stub himmel patched')" "1"

new_case red20c
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
STAMP20C="$CASE_QMD_FORK_DIR/.himmel-build-ok"
GLOBAL_DIR20C="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR20C")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR20C"
CASE_QMD_COLLECTION_PATH="$CASE_QMD_FORK_DIR"
( prov_begin --writer install.sh -- seed-red20c >/dev/null
  prov_record create file "$STAMP20C" --pre-absent --post-file "$STAMP20C" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record create symlink "$GLOBAL_DIR20C" --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_record register collection - --unit qmd-vault --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out20c=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc20c=$?
check "RED20c: uninstall exit status" "$rc20c" "0"
check "RED20c: the question names the path" \
  "$(printf '%s\n' "$out20c" | grep -c -F "Remove the qmd search tool himmel installed at $CASE_QMD_FORK_DIR? Your search index stays. [y/N]")" "1"
check "RED20c: a y removes the fork checkout dir" "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
check "RED20c: a removed line is printed" \
  "$(printf '%s\n' "$out20c" | grep -c 'removed:.*qmd fork checkout')" "1"
check "RED20c: --purge-state removes the global symlink" "$([ -L "$GLOBAL_DIR20C" ] && echo yes || echo no)" "no"
check "RED20c: a y to the checkout never calls qmd collection remove" \
  "$(cat "$CASE_DIR/qmd.log" 2>/dev/null | grep -c 'collection remove')" "0"
check "RED20c: the collection is named as kept" "$(printf '%s\n' "$out20c" | grep -c -F "$KEPT_INDEX")" "1"
unset out20c rc20c

echo "==== RED21 (slice3): pre-existing qmd (no qmd-fork ledger rows) survives both modes byte-identical ===="
new_case red21a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
STAMP21A="$CASE_QMD_FORK_DIR/.himmel-build-ok"; printf 'preexisting\n' > "$STAMP21A"
GLOBAL_DIR21A="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR21A")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR21A"
STUB21A="$CASE_DIR/stub-qmd-21a"; printf 'preexisting stub\n' > "$STUB21A"
cp "$STUB21A" "$SUITE_TMP/red21a-stub-before"
( prov_begin --writer install.sh -- seed-red21a >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit '/unrelated' --scope user --class code --row user-settings \
    --writer install.sh --pre-json 'null' --post-json 'null' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
out21a=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc21a=$?
check "RED21a: uninstall exit status" "$rc21a" "0"
check "RED21a: default run keeps the fork checkout stamp byte-identical" "$(cat "$STAMP21A")" "preexisting"
check "RED21a: default run keeps the global symlink pointed at the fork dir" \
  "$(readlink "$GLOBAL_DIR21A" 2>/dev/null)" "$CASE_QMD_FORK_DIR"
check "RED21a: default run keeps the stub byte-identical" "$(cat "$STUB21A")" "$(cat "$SUITE_TMP/red21a-stub-before")"
check "RED21a: stub kept line printed" \
  "$(printf '%s\n' "$out21a" | grep -c 'qmd plugin stub himmel patched')" "1"

new_case red21b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
STAMP21B="$CASE_QMD_FORK_DIR/.himmel-build-ok"; printf 'preexisting\n' > "$STAMP21B"
GLOBAL_DIR21B="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR21B")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR21B"
STUB21B="$CASE_DIR/stub-qmd-21b"; printf 'preexisting stub\n' > "$STUB21B"
cp "$STUB21B" "$SUITE_TMP/red21b-stub-before"
( prov_begin --writer install.sh -- seed-red21b >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit '/unrelated' --scope user --class code --row user-settings \
    --writer install.sh --pre-json 'null' --post-json 'null' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
out21b=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc21b=$?
check "RED21b: uninstall exit status" "$rc21b" "0"
check "RED21b: --purge-state still keeps a pre-existing fork checkout stamp byte-identical" "$(cat "$STAMP21B")" "preexisting"
check "RED21b: --purge-state still keeps the global symlink pointed at the fork dir" \
  "$(readlink "$GLOBAL_DIR21B" 2>/dev/null)" "$CASE_QMD_FORK_DIR"
check "RED21b: --purge-state never calls qmd collection remove for an unrecorded collection" \
  "$(grep -c 'collection remove' "$CASE_DIR/qmd.log" 2>/dev/null || echo 0)" "0"
check "RED21b: --purge-state still keeps the stub byte-identical" "$(cat "$STUB21B")" "$(cat "$SUITE_TMP/red21b-stub-before")"
check "RED21b: stub kept line still printed under --purge-state" \
  "$(printf '%s\n' "$out21b" | grep -c 'qmd plugin stub himmel patched')" "1"

echo "==== RED22 (slice3): no ledger at all -- --purge-state keeps qmd, it cannot tell installed from pre-existing ===="
new_case red22
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
STAMP22="$CASE_QMD_FORK_DIR/.himmel-build-ok"; printf 'no-ledger\n' > "$STAMP22"
GLOBAL_DIR22="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
mkdir -p "$(dirname "$GLOBAL_DIR22")"
ln -s "$CASE_QMD_FORK_DIR" "$GLOBAL_DIR22"
STUB22="$CASE_DIR/stub-qmd-22"; printf 'no-ledger stub\n' > "$STUB22"
cp "$STUB22" "$SUITE_TMP/red22-stub-before"
out22=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc22=$?
check "RED22: uninstall exit status" "$rc22" "0"
check "RED22: --purge-state with no ledger keeps the fork checkout stamp byte-identical" "$(cat "$STAMP22")" "no-ledger"
check "RED22: --purge-state with no ledger keeps the global symlink pointed at the fork dir" \
  "$(readlink "$GLOBAL_DIR22" 2>/dev/null)" "$CASE_QMD_FORK_DIR"
check "RED22: --purge-state with no ledger never calls qmd collection remove" \
  "$(grep -c 'collection remove' "$CASE_DIR/qmd.log" 2>/dev/null || echo 0)" "0"
check "RED22: --purge-state with no ledger keeps the stub byte-identical" "$(cat "$STUB22")" "$(cat "$SUITE_TMP/red22-stub-before")"
check "RED22: no-ledger kept message printed" \
  "$(printf '%s\n' "$out22" | grep -c 'provenance cannot tell a himmel-created qmd')" "1"
check "RED22: stub kept line printed" \
  "$(printf '%s\n' "$out22" | grep -c 'qmd plugin stub himmel patched')" "1"

echo "==== RED23 (slice3 chief ruling 1): a redirected/tampered fork-checkout stamp path is refused, never rm -rf'd ===="
new_case red23
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
DECOY23="$CASE_DIR/decoy-dir"
mkdir -p "$DECOY23"
STAMP23="$DECOY23/.himmel-build-ok"; printf 'decoy\n' > "$STAMP23"
( prov_begin --writer install.sh -- seed-red23 >/dev/null
  prov_record create file "$STAMP23" --pre-absent --post-file "$STAMP23" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out23=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc23=$?
check "RED23: uninstall reports incomplete (halted) rather than a silent success" "$rc23" "2"
check "RED23: the decoy dir is NOT removed" "$([ -d "$DECOY23" ] && echo yes || echo no)" "yes"
check "RED23: the decoy stamp survives byte-identical" "$(cat "$STAMP23" 2>/dev/null)" "decoy"
check "RED23: a refusal warning is printed" \
  "$(printf '%s\n' "$out23" | grep -c 'refusing to remove unexpected path')" "1"

echo "==== RED24 (slice3 chief ruling 1): a noop (not create) fork-checkout row keeps the dir even under --purge-state ===="
new_case red24
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
STAMP24="$CASE_QMD_FORK_DIR/.himmel-build-ok"; printf 'noop\n' > "$STAMP24"
( prov_begin --writer install.sh -- seed-red24 >/dev/null
  prov_record noop file "$STAMP24" --pre-file "$STAMP24" --post-file "$STAMP24" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
out24=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc24=$?
check "RED24: uninstall exit status" "$rc24" "0"
check "RED24: a noop row keeps the fork checkout dir under --purge-state" "$([ -d "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED24: a noop row keeps the stamp byte-identical" "$(cat "$STAMP24" 2>/dev/null)" "noop"
check "RED24: a noop row is reported kept, not removed" \
  "$(printf '%s\n' "$out24" | grep -c 'removed:.*qmd fork checkout')" "0"

echo "==== RED25 (slice3 chief ruling 1): a file-create row under a DIFFERENT row id is never touched by qmd dirname-removal ===="
new_case red25
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
CASE_BUN_INSTALL="$CASE_DIR/bun"
mkdir -p "$CASE_QMD_FORK_DIR"
OTHERROW25="$CASE_DIR/other-row-dir"
mkdir -p "$OTHERROW25"
STAMP25="$OTHERROW25/.himmel-build-ok"; printf 'other-row\n' > "$STAMP25"
( prov_begin --writer install.sh -- seed-red25 >/dev/null
  prov_record create file "$STAMP25" --pre-absent --post-file "$STAMP25" --scope machine --class code \
    --row not-qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out25=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc25=$?
check "RED25: uninstall exit status" "$rc25" "0"
check "RED25: a file row under a different row id is never removed" "$([ -d "$OTHERROW25" ] && echo yes || echo no)" "yes"
check "RED25: its stamp survives byte-identical" "$(cat "$STAMP25" 2>/dev/null)" "other-row"
check "RED25: the qmd unwire loop never even mentions the other-row path" \
  "$(printf '%s\n' "$out25" | grep -c "$OTHERROW25")" "0"

echo "==== RED27: a qmd fork checkout carrying user work is kept, never rm -rf'd, even under --purge-state ===="
new_case red27a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
( prov_begin --writer install.sh -- seed-red27a >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out27a=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc27a=$?
check "RED27a: uninstall exit status" "$rc27a" "0"
check "RED27a: a clean git fork checkout IS removed after a y" "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
check "RED27a: a removed line is printed" \
  "$(printf '%s\n' "$out27a" | grep -c 'removed:.*qmd fork checkout')" "1"

new_case red27b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
printf 'edited by the user\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
( prov_begin --writer install.sh -- seed-red27b >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out27b=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc27b=$?
check "RED27b: uninstall exit status" "$rc27b" "0"
check "RED27b: a fork checkout with a modified tracked file is KEPT under --purge-state" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED27b: the edit survives byte-identical" "$(cat "$CASE_QMD_FORK_DIR/tracked.txt")" "edited by the user"
check "RED27b: a user-modified kept line is printed" \
  "$(printf '%s\n' "$out27b" | grep -c 'kept:.*user-modified: uncommitted changes')" "1"

new_case red27c
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
printf 'new file\n' > "$CASE_QMD_FORK_DIR/untracked.txt"
( prov_begin --writer install.sh -- seed-red27c >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out27c=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc27c=$?
check "RED27c: uninstall exit status" "$rc27c" "0"
check "RED27c: a fork checkout with an untracked file is KEPT under --purge-state" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED27c: the untracked file survives" "$([ -f "$CASE_QMD_FORK_DIR/untracked.txt" ] && echo yes || echo no)" "yes"
check "RED27c: a user-modified kept line is printed" \
  "$(printf '%s\n' "$out27c" | grep -c 'kept:.*user-modified: uncommitted changes')" "1"

new_case red27d
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
printf 'local work\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
git -C "$CASE_QMD_FORK_DIR" commit -q -am "local unpushed commit"
( prov_begin --writer install.sh -- seed-red27d >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out27d=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc27d=$?
check "RED27d: uninstall exit status" "$rc27d" "0"
check "RED27d: a fork checkout with an unpushed local commit is KEPT under --purge-state" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED27d: a user-modified kept line is printed" \
  "$(printf '%s\n' "$out27d" | grep -c 'kept:.*user-modified: unpushed local commits')" "1"

echo "==== RED28: a qmd fork checkout carrying user data in a git-ignored path is kept ===="

new_case red28a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
mkdir -p "$CASE_QMD_FORK_DIR/node_modules" "$CASE_QMD_FORK_DIR/dist"
printf 'pkg\n' > "$CASE_QMD_FORK_DIR/node_modules/pkg.js"
printf 'out\n' > "$CASE_QMD_FORK_DIR/dist/out.js"
( prov_begin --writer install.sh -- seed-red28a >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out28a=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc28a=$?
check "RED28a: uninstall exit status" "$rc28a" "0"
check "RED28a: a fork checkout holding only allowlisted build output IS removed after a y" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
check "RED28a: a removed line is printed" \
  "$(printf '%s\n' "$out28a" | grep -c 'removed:.*qmd fork checkout')" "1"

new_case red28b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
mkdir -p "$CASE_QMD_FORK_DIR/notes"
printf 'secret user note\n' > "$CASE_QMD_FORK_DIR/notes/mine.txt"
( prov_begin --writer install.sh -- seed-red28b >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out28b=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc28b=$?
check "RED28b: uninstall exit status" "$rc28b" "0"
check "RED28b: a fork checkout with a user file in an ignored path outside the allowlist is KEPT under --purge-state" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED28b: the user's note survives" "$(cat "$CASE_QMD_FORK_DIR/notes/mine.txt")" "secret user note"
check "RED28b: a user-modified kept line is printed" \
  "$(printf '%s\n' "$out28b" | grep -c 'kept:.*user-modified: ignored files outside the build output')" "1"

new_case red28c
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
mkdir -p "$CASE_QMD_FORK_DIR/node_modules"
printf 'not really a package\n' > "$CASE_QMD_FORK_DIR/node_modules/users-own-file.txt"
( prov_begin --writer install.sh -- seed-red28c >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out28c=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc28c=$?
check "RED28c: uninstall exit status" "$rc28c" "0"
check "RED28c: a user file inside an allowlisted build dir (node_modules/) is REMOVED with the checkout after a y" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
check "RED28c: a removed line is printed" \
  "$(printf '%s\n' "$out28c" | grep -c 'removed:.*qmd fork checkout')" "1"

echo "==== RED29 (regression from #1175): the build stamp itself never blocks removal ===="
new_case red29a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
( prov_begin --writer install.sh -- seed-red29a >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out29a=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc29a=$?
check "RED29a: uninstall exit status" "$rc29a" "0"
check "RED29a: a freshly built (stamp-only-dirty) fork checkout IS removed after a y" \
  "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
check "RED29a: never reports the stamp itself as a user modification" \
  "$(printf '%s\n' "$out29a" | grep -c 'kept:.*user-modified')" "0"

echo "==== RED30: a collection unit in the ledger is kept, re-pointed or not, and qmd is never asked about it ===="
tok30=$(printf 'collection\nqmd-vault\n/vaultA\n**/*.md' | _prov_sha256)
for sub in repointed control; do
  new_case "red30-$sub"
  ( prov_begin --writer install.sh -- "seed-red30-$sub" >/dev/null
    prov_record register collection - --unit qmd-vault --post-text "$tok30" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1 >/dev/null
    prov_end ok >/dev/null )
  if [ "$sub" = repointed ]; then CASE_QMD_COLLECTION_PATH=/vaultB; else CASE_QMD_COLLECTION_PATH=/vaultA; fi
  out30=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc30=$?
  check "RED30 $sub: uninstall exit status" "$rc30" "0"
  check "RED30 $sub: qmd collection remove is never called" \
    "$(cat "$CASE_DIR/qmd.log" 2>/dev/null | grep -c 'collection remove')" "0"
  check "RED30 $sub: qmd is never called" "$([ -s "$CASE_DIR/qmd.log" ] && echo called || echo none)" "none"
  check "RED30 $sub: the collection is named as kept" "$(printf '%s\n' "$out30" | grep -c -F "$KEPT_INDEX")" "1"
done
unset rc30 tok30 out30

echo "==== RED31 (S17): a plugin/marketplace re-pointed after install survives --purge-state ===="
new_case red31-tok
# shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
mkdir -p "$HOME/.claude/plugins"
# shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
printf '{"himmel":{"source":{"source":"directory","path":"/clone"}}}\n' > "$HOME/.claude/plugins/known_marketplaces.json"
# shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
printf '{"version":2,"plugins":{"himmel-ops@himmel":[{"scope":"user"}]}}\n' > "$HOME/.claude/plugins/installed_plugins.json"
mkt_tok31=$(_provid_marketplace '{"unit":"himmel"}')
plug_tok31=$(_provid_plugin '{"unit":"himmel-ops@himmel","fields":{"cli_scope":"user","project_path":"","marketplace":"himmel"}}')

for sub in repointed control; do
  new_case "red31-$sub"
  # shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
  mkdir -p "$HOME/.claude/plugins"
  if [ "$sub" = repointed ]; then
    # shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
    printf '{"himmel":{"source":{"source":"directory","path":"/elsewhere"}}}\n' > "$HOME/.claude/plugins/known_marketplaces.json"
  else
    # shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
    printf '{"himmel":{"source":{"source":"directory","path":"/clone"}}}\n' > "$HOME/.claude/plugins/known_marketplaces.json"
  fi
  # shellcheck disable=SC2031  # HOME is new_case's top-level export, not a subshell leak
  printf '{"version":2,"plugins":{"himmel-ops@himmel":[{"scope":"user"}]}}\n' > "$HOME/.claude/plugins/installed_plugins.json"
  ( prov_begin --writer install-plugins.sh -- "seed-red31-$sub" >/dev/null
    prov_record register marketplace - --unit himmel --scope machine --class code \
      --writer install-plugins.sh --row marketplaces --field 'cli_scope="user"' --field preexisted=false \
      --post-text "$mkt_tok31" --field identity_v=1 >/dev/null
    prov_record register plugin - --unit himmel-ops@himmel --scope machine --class code \
      --writer install-plugins.sh --row plugins --field 'cli_scope="user"' --field 'marketplace="himmel"' \
      --field 'project_path=""' --field preexisted=false \
      --post-text "$plug_tok31" --field identity_v=1 >/dev/null
    prov_end ok >/dev/null )
  printf '[{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$CASE_PLUGINS_JSON"
  printf '[{"name":"himmel"}]\n' > "$CASE_MARKETPLACES_JSON"
  out31=$(run_uninstall --yes --purge-state --skip-tasks --skip-hooks --skip-settings); rc31=$?
  check "RED31 $sub: uninstall exit status" "$rc31" "0"
  if [ "$sub" = repointed ]; then
    check "RED31 $sub: marketplace kept (changed since install)" \
      "$(printf '%s\n' "$out31" | grep -c 'kept (changed since install): himmel$')" "1"
    check "RED31 $sub: plugin kept (changed since install)" \
      "$(printf '%s\n' "$out31" | grep -c 'kept (changed since install): himmel-ops@himmel$')" "1"
    check "RED31 $sub: plugin left installed" \
      "$(jq -r '[.[] | select(.id=="himmel-ops@himmel")] | length' "$CASE_PLUGINS_JSON")" "1"
    check "RED31 $sub: marketplace left registered" \
      "$(jq -r '[.[] | select(.name=="himmel")] | length' "$CASE_MARKETPLACES_JSON")" "1"
  else
    check "RED31 $sub: plugin removed" \
      "$(jq -r '[.[] | select(.id=="himmel-ops@himmel")] | length' "$CASE_PLUGINS_JSON")" "0"
    check "RED31 $sub: marketplace removed" \
      "$(jq -r '[.[] | select(.name=="himmel")] | length' "$CASE_MARKETPLACES_JSON")" "0"
  fi
done
unset mkt_tok31 plug_tok31 rc31 out31

echo "==== RED32 (S18): a cron line edited after install survives --purge-state ===="
tok32=$(printf 'job\n0 3 * * * run.sh # HIMMEL-Qmd-Reindex' | _prov_sha256)
for sub in edited control duplicated; do
  new_case "red32-$sub"
  ( prov_begin --writer cadence-arm -- "seed-red32-$sub" >/dev/null
    prov_record register job - --unit HIMMEL-Qmd-Reindex --scope user --class code \
      --writer cadence-arm --field 'scheduler="cron"' --field preexisted=false \
      --post-text "$tok32" --field identity_v=1 >/dev/null
    prov_end ok >/dev/null )
  CASE_CRONTAB_FILE="$CASE_DIR/crontab.txt"
  case "$sub" in
    edited)     printf '0 4 * * * run.sh # HIMMEL-Qmd-Reindex\n' > "$CASE_CRONTAB_FILE" ;;
    control)    printf '0 3 * * * run.sh # HIMMEL-Qmd-Reindex\n' > "$CASE_CRONTAB_FILE" ;;
    duplicated) printf '0 3 * * * run.sh # HIMMEL-Qmd-Reindex\n0 5 * * * other.sh # HIMMEL-Qmd-Reindex\n' > "$CASE_CRONTAB_FILE" ;;
  esac
  out32=$(run_uninstall --yes --skip-plugins --skip-hooks --skip-settings); rc32=$?
  check "RED32 $sub: uninstall exit status" "$rc32" "0"
  case "$sub" in
    edited)
      check "RED32 $sub: kept cron line (user-modified)" \
        "$(printf '%s\n' "$out32" | grep -c 'kept cron line HIMMEL-Qmd-Reindex (user-modified)')" "1"
      check "RED32 $sub: the edited line survives in the crontab" \
        "$(cat "$CASE_CRONTAB_FILE")" "0 4 * * * run.sh # HIMMEL-Qmd-Reindex" ;;
    control)
      check "RED32 $sub: removed cron job reported" \
        "$(printf '%s\n' "$out32" | grep -c 'removed cron job: HIMMEL-Qmd-Reindex')" "1"
      check "RED32 $sub: the line is gone from the crontab" \
        "$(cat "$CASE_CRONTAB_FILE")" "" ;;
    duplicated)
      check "RED32 $sub: kept cron line (identity-unreadable)" \
        "$(printf '%s\n' "$out32" | grep -c 'kept cron line HIMMEL-Qmd-Reindex (identity-unreadable)')" "1"
      check "RED32 $sub: both duplicated lines survive" \
        "$(wc -l < "$CASE_CRONTAB_FILE" | tr -d ' ')" "2" ;;
  esac
done
unset tok32 rc32 out32

echo "==== RED33 (S4): the daily graph pass armed through its real arm is removed by a plain uninstall ===="
new_case red33
CASE_CRONTAB_FILE="$CASE_DIR/crontab.txt"
mkdir -p "$CASE_DIR/tools"
printf '#!/bin/sh\nexit 0\n' > "$CASE_DIR/tools/graphify"; chmod 755 "$CASE_DIR/tools/graphify"
arm33=$(PATH="$CASE_DIR/tools:$SUITE_TMP/bin:$PATH" CRONTAB_STATE_FILE="$CASE_CRONTAB_FILE" GRAPH_CHOICES_CRONTAB="$SUITE_TMP/bin/crontab" \
  bash "$repo_root/scripts/graphify/graph-choices-cadence.sh" arm --time 04:40 2>&1); rc_arm33=$?
check "RED33 the real arm exits 0" "$rc_arm33" "0"
check "RED33 the cron row is armed" "$(grep -c '# HIMMEL-GraphChoices$' "$CASE_CRONTAB_FILE")" "1"
check "RED33 the runner directory exists" "$([ -x "$HOME/.claude/graph-choices-cadence/graph-choices.sh" ] && echo yes || echo no)" "yes"
mkdir -p "$HOME/.local/share/himmel/graphify/choices/c1/graphify-out"
printf '{}\n' > "$HOME/.local/share/himmel/graphify/choices/c1/graphify-out/graph.json"
check "RED33 the choices graph fixture is in place" "$([ -f "$HOME/.local/share/himmel/graphify/choices/c1/graphify-out/graph.json" ] && echo yes || echo no)" "yes"
out33=$(run_uninstall --yes --skip-plugins --skip-hooks --skip-settings); rc33=$?
check "RED33 uninstall exit status" "$rc33" "0"
check "RED33 the cron row is gone" "$(grep -c 'HIMMEL-GraphChoices' "$CASE_CRONTAB_FILE")" "0"
check "RED33 the runner directory is gone" "$([ -e "$HOME/.claude/graph-choices-cadence" ] && echo present || echo gone)" "gone"
check "RED33 choices/ is gone" "$([ -e "$HOME/.local/share/himmel/graphify/choices" ] && echo present || echo gone)" "gone"
unset arm33 rc_arm33 out33 rc33


echo "==== RED34: only the documented fork path passes the removal guard ===="
new_case red34a
sed -n '/^squash_leading_slashes() {/,/^}/p;/^canonicalize_target() {/,/^}/p;/^normalize_lexical() {/,/^}/p;/^target_has_symlinked_component_below_home() {/,/^}/p;/^protected_path() {/,/^}/p;/^suspicious_rm_path() {/,/^}/p' \
  "$repo_root/scripts/uninstall.sh" > "$SUITE_TMP/guard.sh"
guard34() { ( . "$SUITE_TMP/guard.sh"; if suspicious_rm_path "$1"; then echo suspicious; else echo ok; fi ); }
mkdir -p "$CASE_DIR/.himmel/qmd-fork" "$CASE_DIR/.himmel/other-fork" "$CASE_DIR/elsewhere"
check "RED34a: a plain ~/.himmel/qmd-fork is not suspicious" "$(guard34 "$CASE_DIR/.himmel/qmd-fork")" "ok"
check "RED34a: another directory beside it is still suspicious" "$(guard34 "$CASE_DIR/.himmel/other-fork")" "suspicious"
ln -s .himmel "$CASE_DIR/viadir"
check "RED34a: ~/.himmel/qmd-fork reached through a symlinked directory is suspicious" "$(guard34 "$CASE_DIR/viadir/qmd-fork")" "suspicious"
rmdir "$CASE_DIR/.himmel/qmd-fork"; ln -s "$CASE_DIR/elsewhere" "$CASE_DIR/.himmel/qmd-fork"
check "RED34a: a symlinked ~/.himmel/qmd-fork is suspicious" "$(guard34 "$CASE_DIR/.himmel/qmd-fork")" "suspicious"

new_case red34b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/other-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
( prov_begin --writer install.sh -- seed-red34b >/dev/null
  prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
    --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out34b=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc34b=$?
check "RED34b: uninstall reports incomplete for a fork outside the documented path" "$rc34b" "2"
check "RED34b: that checkout is NOT removed" "$([ -d "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "yes"
check "RED34b: the suspicious-path refusal is printed" \
  "$(printf '%s\n' "$out34b" | grep -c 'refusing suspicious path')" "1"
unset out34b rc34b

echo "==== RED35: uninstall removes the command shims himmel wrote and keeps any other file ===="
new_case red35a
BIN35="$CASE_DIR/.local/bin"; mkdir -p "$BIN35"
printf '#!/usr/bin/env sh\n# himmel-qmd-wrapper: runs the egress gate\nexec true\n' > "$BIN35/qmd"
printf '#!/usr/bin/env sh\n# generated by himmelctl\nexec node "$(dirname "$0")/himmelctl.js" "$@"\n' > "$BIN35/himmel"
cp "$BIN35/himmel" "$BIN35/himmelctl"
printf "'use strict';\n// generated by himmelctl\n" > "$BIN35/himmelctl.js"
out35a=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc35a=$?
check "RED35a: uninstall exit status" "$rc35a" "0"
for f35 in qmd himmel himmelctl himmelctl.js; do
  check "RED35a: our $f35 shim is removed" "$([ -e "$BIN35/$f35" ] || [ -L "$BIN35/$f35" ] && echo present || echo gone)" "gone"
done

new_case red35b
BIN35="$CASE_DIR/.local/bin"; mkdir -p "$BIN35"
printf '#!/bin/sh\necho my own qmd\n' > "$BIN35/qmd"
printf '#!/bin/sh\n# generated by himmelctl-helper\n' > "$BIN35/himmel"
printf '#!/bin/sh\n# himmel-qmd-wrapper-but-not: no\n' > "$BIN35/himmelctl"
ln -s "$CASE_DIR/elsewhere" "$BIN35/himmelctl.js"
for f35 in qmd himmel himmelctl; do cp "$BIN35/$f35" "$SUITE_TMP/red35b-$f35"; done
out35b=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc35b=$?
check "RED35b: uninstall exit status" "$rc35b" "0"
for f35 in qmd himmel himmelctl; do
  check "RED35b: a foreign $f35 survives byte-identical" "$(cat "$BIN35/$f35" 2>/dev/null)" "$(cat "$SUITE_TMP/red35b-$f35")"
done
check "RED35b: a symlink named himmelctl.js survives" "$(readlink "$BIN35/himmelctl.js" 2>/dev/null)" "$CASE_DIR/elsewhere"
new_case red35c
mkdir -p "$CASE_DIR/.local" "$CASE_DIR/real-bin"
ln -s "$CASE_DIR/real-bin" "$CASE_DIR/.local/bin"
printf '#!/usr/bin/env sh\n# generated by himmelctl\n' > "$CASE_DIR/real-bin/himmel"
out35c=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc35c=$?
check "RED35c: uninstall exit status" "$rc35c" "0"
check "RED35c: a launcher behind a symlinked bin dir is not followed" "$([ -e "$CASE_DIR/real-bin/himmel" ] && echo present || echo gone)" "present"
unset out35a rc35a out35b rc35b out35c rc35c BIN35 f35

echo "==== RED36: uninstall stops the qmd server the install started, and only that one ===="
_red36_proc() {
  perl -e 'exec {$^X} "bun", "-e", "sleep 1000", @ARGV' "$@" >/dev/null 2>&1 &
  echo $!
}
_red36_plain() {
  bash "$SUITE_TMP/standin.sh" "$@" >/dev/null 2>&1 &
  echo $!
}
_red36_alive() { kill -0 "$1" 2>/dev/null && echo alive || echo gone; }
printf '#!/usr/bin/env bash\nwhile :; do sleep 1; done\n' > "$SUITE_TMP/standin.sh"
_red36_seed() {
  _red_seed_git_fork "$1"
  ( prov_begin --writer install.sh -- "seed-$2" >/dev/null
    prov_record create file "$1/.himmel-build-ok" --pre-absent --post-file "$1/.himmel-build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    prov_end ok >/dev/null )
}

new_case red36a
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red36_seed "$CASE_QMD_FORK_DIR" red36a
srv36a=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" mcp --http --port 18181)
srv36a_idx=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" --index other mcp --http --port 18183)
decoy36a_path=$(_red36_proc "$CASE_DIR/elsewhere/qmd.js" mcp --http --port 18181)
decoy36a_cmd=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" status)
decoy36a_exe=$(_red36_plain "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" mcp --http --port 18181)
sleep 1
check "RED36a: stand-in server is running before uninstall" "$(_red36_alive "$srv36a")" "alive"
out36a=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc36a=$?
check "RED36a: uninstall exit status" "$rc36a" "0"
check "RED36a: the fork-path server is stopped" "$(_red36_alive "$srv36a")" "gone"
check "RED36a: the fork-path server of a named index is stopped" "$(_red36_alive "$srv36a_idx")" "gone"
check "RED36a: a qmd server from another path survives" "$(_red36_alive "$decoy36a_path")" "alive"
check "RED36a: a fork-path process that is not an mcp --http server survives" "$(_red36_alive "$decoy36a_cmd")" "alive"
check "RED36a: a process that is not bun or node but names the fork path and mcp --http survives" "$(_red36_alive "$decoy36a_exe")" "alive"
check "RED36a: the stop is reported" "$(printf '%s\n' "$out36a" | grep -c 'stopped: qmd server pid')" "2"
out36a2=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc36a2=$?
check "RED36a: a second uninstall with no server running exits 0" "$rc36a2" "0"
kill "$srv36a" "$srv36a_idx" "$decoy36a_path" "$decoy36a_cmd" "$decoy36a_exe" 2>/dev/null
unset srv36a srv36a_idx decoy36a_path decoy36a_cmd decoy36a_exe out36a out36a2 rc36a rc36a2

new_case red36b
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red36_seed "$CASE_QMD_FORK_DIR" red36b
srv36b=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" mcp --http --port 18181)
sleep 1
out36b=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc36b=$?
check "RED36b: --purge-state exit status" "$rc36b" "0"
check "RED36b: the server is stopped" "$(_red36_alive "$srv36b")" "gone"
check "RED36b: the checkout is removed" "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
kill "$srv36b" 2>/dev/null
unset srv36b out36b rc36b

new_case red36c
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
mkdir -p "$CASE_QMD_FORK_DIR"
printf 'preexisting\n' > "$CASE_QMD_FORK_DIR/.himmel-build-ok"
( prov_begin --writer install.sh -- seed-red36c >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit '/unrelated' --scope user --class code --row user-settings \
    --writer install.sh --pre-json 'null' --post-json 'null' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
srv36c=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" mcp --http --port 18181)
sleep 1
out36c=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc36c=$?
check "RED36c: uninstall exit status" "$rc36c" "0"
check "RED36c: a server of a pre-existing qmd (no create in the ledger) survives" "$(_red36_alive "$srv36c")" "alive"
kill "$srv36c" 2>/dev/null
unset srv36c out36c rc36c

new_case red36d
ln -s "$CASE_DIR" "$SUITE_TMP/home36d"
export HOME="$SUITE_TMP/home36d"
_red36d_probe() (
  cd "$CASE_DIR/cwd" || exit 2
  HIMMEL_USER_SETTINGS="$CASE_SETTINGS" TELEGRAM_CHANNEL_DIR="$HOME/.claude/channels/telegram" \
    BRIDGE_ROOT="$HOME/.claude/handover/bridge" HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel"
  export HIMMEL_USER_SETTINGS TELEGRAM_CHANNEL_DIR BRIDGE_ROOT HIMMELCTL_CACHE_DIR HIMMEL_PROVENANCE_DIR
  . "$repo_root/scripts/uninstall.sh" --source-only >/dev/null 2>&1 || exit 2
  declare -F real_home_check >/dev/null || exit 2
  if real_home_check >/dev/null 2>&1; then exit 1; fi
  exit 0
)
_red36d_run() {
  CASE_QMD_FORK_DIR="$HOME/.himmel/qmd-fork"
  _red36_seed "$CASE_QMD_FORK_DIR" red36d
  srv36d=$(_red36_proc "$CASE_QMD_FORK_DIR/dist/cli/qmd.js" mcp --http --port 18181)
  sleep 1
  out36d=$(run_uninstall_ask y --purge-state --skip-tasks --skip-plugins --skip-hooks); rc36d=$?
  check "RED36d: a HOME reached through a symlink: --purge-state exit status" "$rc36d" "0"
  check "RED36d: the server is stopped" "$(_red36_alive "$srv36d")" "gone"
  check "RED36d: the default fork path is removed" "$([ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no)" "no"
  [ "$rc36d" -eq 0 ] || printf '%s\n' "$out36d" | head -8 | sed 's/^/  RED36d out: /'
  kill "$srv36d" 2>/dev/null
  unset srv36d out36d rc36d
}
_red36d_probe; probe36d=$?
case "$probe36d" in
  0) echo "skip - RED36d: real_home_check refuses a symlinked HOME that resolves inside the real home, and this run's scratch dir is inside it" ;;
  1) _red36d_run ;;
  *) check "RED36d: the real-home probe could load uninstall.sh" "$probe36d" "0 or 1" ;;
esac
unset probe36d

echo "==== RED37: --purge-state removes the qmd boot unit himmel wrote (and its enable link), nothing else ===="
_red37_seed() {
  U37="$CASE_DIR/.config/systemd/user"; mkdir -p "$U37/default.target.wants"
  printf '[Unit]\nDescription=Himmel qmd search server (starts before the chief and workers)\nBefore=himmel-recover.service\n\n[Service]\nType=oneshot\nRemainAfterExit=yes\nTimeoutStartSec=120\nEnvironment=PATH=%%h/.bun/bin:/usr/local/bin:/usr/bin:/bin\nExecStart=/usr/bin/env bash "/gone/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh"\n\n[Install]\nWantedBy=default.target\n' > "$U37/qmd-daemon.service"
  ln -s "$U37/qmd-daemon.service" "$U37/default.target.wants/qmd-daemon.service"
  cp "$U37/qmd-daemon.service" "$U37/qmd-daemon-named.service"
  SC37="$CASE_DIR/systemctl-calls.log"; : > "$SC37"
  printf '#!/bin/sh\necho "$*" >> "%s"\n' "$SC37" > "$CASE_DIR/fake-systemctl"; chmod 755 "$CASE_DIR/fake-systemctl"
  export QMD_SYSTEMCTL="$CASE_DIR/fake-systemctl"
}
new_case red37a
_red37_seed
out37a=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37a=$?
check "RED37a: uninstall exit status" "$rc37a" "0"
check "RED37a: the qmd-daemon.service unit is removed" "$([ -e "$U37/qmd-daemon.service" ] || [ -L "$U37/qmd-daemon.service" ] && echo present || echo gone)" "gone"
check "RED37a: its enable symlink is removed (not left dangling)" "$([ -e "$U37/default.target.wants/qmd-daemon.service" ] || [ -L "$U37/default.target.wants/qmd-daemon.service" ] && echo present || echo gone)" "gone"
check "RED37a: a named-index unit is not touched" "$([ -e "$U37/qmd-daemon-named.service" ] && echo present || echo gone)" "present"
check "RED37a: the user manager is reloaded once" "$(grep -c -e '--user daemon-reload' "$SC37")" "1"
check "RED37a: nothing is stopped or disabled through systemctl" "$(grep -c -E 'stop|disable|--now' "$SC37")" "0"

new_case red37b
_red37_seed
out37b=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks); rc37b=$?
check "RED37b: uninstall exit status" "$rc37b" "0"
check "RED37b: without --purge-state the unit is kept" "$([ -e "$U37/qmd-daemon.service" ] && echo present || echo gone)" "present"
check "RED37b: without --purge-state the enable link is kept" "$([ -L "$U37/default.target.wants/qmd-daemon.service" ] && echo present || echo gone)" "present"

new_case red37c
_red37_seed
printf '[Unit]\nDescription=my own qmd\n[Service]\nExecStart=/bin/true\n' > "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37c-keep"
out37c=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37c=$?
check "RED37c: uninstall exit status" "$rc37c" "0"
check "RED37c: a qmd-daemon.service that is not himmel's survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37c-keep")"
check "RED37c: its enable link survives" "$([ -L "$U37/default.target.wants/qmd-daemon.service" ] && echo present || echo gone)" "present"
new_case red37d
_red37_seed
mkdir -p "$CASE_DIR/elsewhere-wants"
rm -rf "$U37/default.target.wants"
ln -s "$U37/qmd-daemon.service" "$CASE_DIR/elsewhere-wants/qmd-daemon.service"
ln -s "$CASE_DIR/elsewhere-wants" "$U37/default.target.wants"
out37d=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37d=$?
check "RED37d: uninstall exit status" "$rc37d" "0"
check "RED37d: a link reached through a symlinked default.target.wants is not unlinked" "$([ -L "$CASE_DIR/elsewhere-wants/qmd-daemon.service" ] && echo present || echo gone)" "present"
check "RED37d: the symlinked default.target.wants itself survives" "$([ -L "$U37/default.target.wants" ] && echo present || echo gone)" "present"

new_case red37e
_red37_seed
rm -f "$U37/default.target.wants/qmd-daemon.service"
ln -s "$CASE_DIR/other.service" "$U37/default.target.wants/qmd-daemon.service"
out37e=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37e=$?
check "RED37e: uninstall exit status" "$rc37e" "0"
check "RED37e: an enable link that points at another file is left alone" "$(readlink "$U37/default.target.wants/qmd-daemon.service" 2>/dev/null)" "$CASE_DIR/other.service"
check "RED37e: the himmel unit itself is still removed" "$([ -e "$U37/qmd-daemon.service" ] || [ -L "$U37/qmd-daemon.service" ] && echo present || echo gone)" "gone"

new_case red37f
_red37_seed
grep -v '^ExecStart=' "$U37/qmd-daemon.service" > "$CASE_DIR/red37f.unit"
printf 'ExecStart=/usr/bin/echo ensure-qmd-daemon.sh\n' >> "$CASE_DIR/red37f.unit"
cp "$CASE_DIR/red37f.unit" "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37f-keep"
out37f=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37f=$?
check "RED37f: uninstall exit status" "$rc37f" "0"
check "RED37f: a unit that merely names ensure-qmd-daemon.sh as an argument survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37f-keep")"
check "RED37f: its enable link survives" "$([ -L "$U37/default.target.wants/qmd-daemon.service" ] && echo present || echo gone)" "present"

new_case red37g
_red37_seed
printf 'ExecStart=/bin/true\n' >> "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37g-keep"
out37g=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37g=$?
check "RED37g: a unit with a second ExecStart survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37g-keep")"

new_case red37g2
_red37_seed
printf 'ExecStart = /bin/true\n' >> "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37g2-keep"
out37g2=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37g2=$?
check "RED37g2: a unit with a second ExecStart spelled with spaces around = survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37g2-keep")"

new_case red37g3
_red37_seed
printf 'ExecStart\\\n= /bin/true\n' >> "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37g3-keep"
out37g3=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37g3=$?
check "RED37g3: a unit with a backslash-continued ExecStart survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37g3-keep")"

new_case red37j
_red37_seed
{ head -n 9 "$U37/qmd-daemon.service"; printf 'ExecStart=/usr/bin/env bash "/srv/%%u/ensure-qmd-daemon.sh"\n'; tail -n +11 "$U37/qmd-daemon.service"; } > "$CASE_DIR/red37j.unit"
cp "$CASE_DIR/red37j.unit" "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37j-keep"
out37j=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37j=$?
check "RED37j: a unit whose ExecStart path holds a lone % specifier survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37j-keep")"

new_case red37i
_red37_seed
printf 'Environment=QMD_EXTRA=1\n' >> "$U37/qmd-daemon.service"
cp "$U37/qmd-daemon.service" "$CASE_DIR/red37i-keep"
out37i=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37i=$?
check "RED37i: a unit with any extra line survives byte-identical" "$(cat "$U37/qmd-daemon.service")" "$(cat "$CASE_DIR/red37i-keep")"

new_case red37h
_red37_seed
rm -f "$U37/qmd-daemon.service" "$U37/default.target.wants/qmd-daemon.service"
ln -s "$CASE_DIR/no-such-unit" "$U37/qmd-daemon.service"
out37h=$(run_uninstall --yes --purge-state --skip-tasks --skip-plugins --skip-hooks); rc37h=$?
check "RED37h: uninstall exit status" "$rc37h" "0"
check "RED37h: a dangling symlink named qmd-daemon.service is not himmel's and survives" "$(readlink "$U37/qmd-daemon.service" 2>/dev/null)" "$CASE_DIR/no-such-unit"
unset QMD_SYSTEMCTL U37 SC37 out37a rc37a out37b rc37b out37c rc37c out37d rc37d out37e rc37e out37f rc37f out37g rc37g out37g2 rc37g2 out37g3 rc37g3 out37i rc37i out37j rc37j out37h rc37h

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

uninstall_prov_finish
