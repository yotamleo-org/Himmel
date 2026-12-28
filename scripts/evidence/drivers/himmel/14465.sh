#!/usr/bin/env bash
# evidence: an uninstall in one project is no longer halted by another project's install; a file still to restore there is named with its folder and the later steps run
# verify: fix
# mutate: scripts/uninstall.sh::STEPS_INCOMPLETE+=("[6/8] adopter-scripts:
set -u
# not-shown: a real install (https://github.com/yotamleo-org/Himmel); the record of the two other projects is made up and the plugin steps are skipped

scrub() { sed "s|$w|<scratch>|g"; }
fail() { echo "EVIDENCE-CLAIM fails: $1" | scrub; exit 1; }
setup() { echo "setup: $1"; exit 2; }

command -v jq >/dev/null 2>&1 || setup "jq is absent"
src="$PWD/scripts"
w="$(mktemp -d "${TMPDIR:?}/ev-14465.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox
w="$(cd "$w" && pwd -P)" || setup "no scratch directory"
trap 'rm -rf "$w"' EXIT

h="$w/home"
here="$h/here"
gone="$h/gone"
other="$h/other"
mkdir -p "$h/.claude" "$here" "$gone/scripts" "$other" || setup "no scratch layout"
git init --quiet "$here" || setup "no project"
printf '{}\n' > "$h/.claude/settings.json"

record() {
  HOME="$h" HIMMEL_PROVENANCE_DIR="$w/prov" bash -c '. "$1/lib/provenance.sh" && shift && prov_record "$@" --scope project --class code --row adopter-scripts --writer adopt.sh' _ "$src" "$@" \
    || setup "the install record could not be written"
}
run() {
  rc=0
  out="$(cd "$here" && env -u XDG_STATE_HOME HOME="$h" CLAUDE_CONFIG_DIR="$h/.claude" HIMMELCTL_CACHE_DIR="$h/.claude/himmel" \
      HERMES_HOME="$w/no-hermes" HIMMEL_PROVENANCE_DIR="$w/prov" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$src/uninstall.sh" --yes --skip-tasks --skip-plugins </dev/null 2>&1)" || rc=$?
}

printf 'x\n' > "$gone/scripts/x.sh"
record create file "$gone/scripts/x.sh" --pre-absent --post-file "$gone/scripts/x.sh"
rm -f "$gone/scripts/x.sh"
run
echo "with another project's file already gone: rc $rc"
[ "$rc" -eq 0 ] || fail "a file of another project that is already gone stops the uninstall: $(printf '%s\n' "$out" | grep -m1 'Halted at')"
printf '%s\n' "$out" | grep -q '^Uninstall complete\.' || fail "the uninstall does not say it is complete"

printf 'mine\n' > "$w/before"
printf 'mine\nnode_modules\n' > "$other/.gitignore"
record replace file "$other/.gitignore" --pre-file "$w/before" --backup --post-file "$other/.gitignore"
run
echo "with another project's file still to restore: rc $rc"
printf '%s\n' "$out" | grep -E 'still to restore|Halted at' | head -n 3 | scrub
[ "$rc" -eq 2 ] || fail "a file still to restore elsewhere does not leave the run incomplete"
printf '%s\n' "$out" | grep -qF "run: cd $other && " || fail "the other project's folder is not named with the command"
printf '%s\n' "$out" | grep -q '^\[8/8\]' || fail "the last step did not run"
! printf '%s\n' "$out" | grep -qE 'Halted at|skipped \(halted' || fail "the run halted"
[ -n "$(find "$w/prov/provenance-backups" -type f 2>/dev/null)" ] || fail "the backup of the other project's file is gone"
echo "EVIDENCE-CLAIM holds"
exit 0
