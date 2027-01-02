#!/usr/bin/env bash
# test-uninstall-leftovers.sh — uninstall removes what himmel made and left empty, and nothing else.
set -u
part=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b) part="$2" ;;
    *) echo "test-uninstall-leftovers.sh: --part takes a or b" >&2; exit 1 ;;
  esac
  shift 2
fi
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

failed=0
MKFIFO="$(command -v mkfifo)" || { echo "FAIL: mkfifo required" >&2; exit 1; }
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; failed=$((failed + 1)); }
gone() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1: still there: $2"; fi; }
there() { if [ -e "$2" ]; then ok "$1"; else bad "$1: removed: $2"; fi; }

install_and_uninstall() {
  ( cd "$X/home/proj" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$X/home/proj" </dev/null ) > "$X/adopt.out" 2>&1 \
    || { bad "install: $(tail -n 3 "$X/adopt.out")"; return 1; }
  "$@"
  un_rc=0
  ( cd "$X/home/proj" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 PATH="${STUB_BIN:+$STUB_BIN:}$PATH" bash "$R/scripts/uninstall.sh" --yes --skip-tasks ${UN_FLAG:+"$UN_FLAG"} </dev/null ) > "$X/un.out" 2>&1 \
    || un_rc=$?
  [ -n "${STUB_BIN:-}" ] || [ "$un_rc" -eq 0 ] || bad "uninstall rc: $(tail -n 8 "$X/un.out")"
}

new_case() {
  X="$(mktemp -d "$TMP/left.XXXXXX")" || exit 1
  new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
  git -C "$X/home/proj" add .claude/settings.json || exit 1
  git -C "$X/home/proj" -c user.email=t@t -c user.name=t commit -q --no-verify -m settings || { echo "fixture commit failed" >&2; exit 1; }
  fixture_env
  unset XDG_STATE_HOME
}

own_leftovers() {
  there "the install left its marker" "$X/home/proj/.git/himmel-install-pending"
  mkdir -p "$HOME/.himmel/cache/agy-skills/pin" "$HOME/.himmel/state/config-audit/locks" "$HOME/.local/state/himmel" "$HOME/himmel_tmp"
  : > "$HOME/.himmel/cache/agy-skills/pin/SKILL.md"
  : > "$HOME/.himmel/cache/bank-monitor.state"
  : > "$HOME/.local/state/himmel/bash-ast-timeouts.log"
  mkdir -p "$HOME/.local/state/himmel/bus"
  printf 'abc\n' > "$HOME/.himmel/state/marketplace-built-tree"
  printf 'abc\n' > "$HOME/.himmel/state/jira_cli-built-tree"
  printf 'abc\n' > "$HOME/.himmel/state/config-ui-built-tree"
  : > "$HOME/.himmel/state/external-refresh.tsv"
  : > "$HOME/.himmel/state/external-refresh-12345.tsv"
  : > "$HOME/.himmel/state/external-refresh.tsv.4242"
  mkdir -p "$HOME/himmel_tmp/locks"
  : > "$HOME/.himmel/tmp-reap.log"
  mkdir -p "$HOME/.himmel/tmp-reap.log.d" || exit 1
  : > "$HOME/.himmel/tmp-reap.log.d/run.aB123456.gz" || exit 1
  : > "$HOME/.himmel/state/tmp-reap-last.json"
  : > "$HOME/.himmel/state/tmp-reap.go"
  : > "$HOME/.himmel/state/tmp-reap.passes"
  : > "$HOME/himmel_tmp/locks/tmp-reap-cadence.lock"
  program_files "$HOME/.himmel"
  profile_files
}

profile_file() {
  local sum
  sum="$(sha256sum <<<"$3")" || exit 1
  profile_made="$HOME/.himmel/launch-profiles/$1${sum:0:12}"
  mkdir -p "$profile_made" || exit 1
  printf '%s\n' "$3" > "$profile_made/$2" || exit 1
}

profile_files() {
  profile_file "" chief.json '{"a":1}'
  profile_dir="$profile_made"
  : > "$profile_dir/chief.json.tmp.4242"
  : > "$profile_dir/chief.json.4242.new"
  profile_file mcp- chief.mcp.json '{"mcpServers":{}}'
  profile_mcp="$profile_made"
  mkdir -p "$HOME/.himmel/launch-profiles/0123456789ab"
  : > "$HOME/.himmel/launch-profiles/.gc-stamp"
}

program_files() {
  local stem
  mkdir -p "$1/phase/.lock" "$1/.program.aB1234" "$1/log" || exit 1
  for stem in himmel placed live off .new.aB1234 .new.aB1234.placed .new.aB1234.live; do : > "$1/phase/$stem" || exit 1; done
  "$MKFIFO" "$1/phase/.tick" || exit 1
  mkdir -p "$1/phase/.call.999999999.12345" || exit 1
  : > "$1/phase/.call.999999999.12345/in"
  : > "$1/phase/.call.999999999.12345.late"
  : > "$1/.program.aB1234/pin"
  : > "$1/.program.aB1234/himmel"
  for stem in answered.log fallback.log today.log composed-profiles.jsonl; do : > "$1/log/$stem" || exit 1; done
}

if [ "$part" = a ]; then
new_case
mkdir -p "$X/home/proj/scripts/guardrails"
if install_and_uninstall own_leftovers; then
  gone "a: a folder the install made is removed" "$X/home/proj/scripts/afk"
  gone "a: a nested folder the install made is removed" "$X/home/proj/scripts/hooks"
  gone "a: the commands folder the install made is removed" "$X/home/proj/.claude/commands"
  there "a: a folder that was there before stays, though empty" "$X/home/proj/scripts/guardrails"
  gone "a: the marker of the uncommitted install is removed" "$X/home/proj/.git/himmel-install-pending"
  gone "a: the skill copies are removed" "$HOME/.himmel/cache/agy-skills"
  gone "a: the empty cache folder is removed" "$HOME/.himmel/cache"
  gone "a: the empty lock folder is removed" "$HOME/.himmel/state/config-audit/locks"
  gone "a: the timeout log and its folder are removed" "$HOME/.local/state/himmel"
  gone "a: the update stamp of the marketplace is removed" "$HOME/.himmel/state/marketplace-built-tree"
  gone "a: the update stamp of the jira tool is removed" "$HOME/.himmel/state/jira_cli-built-tree"
  gone "a: the update stamp of the config UI is removed" "$HOME/.himmel/state/config-ui-built-tree"
  gone "a: the update's retry rows are removed" "$HOME/.himmel/state/external-refresh.tsv"
  gone "a: the update's retry rows of another profile are removed" "$HOME/.himmel/state/external-refresh-12345.tsv"
  gone "a: an unfinished write of the retry rows is removed" "$HOME/.himmel/state/external-refresh.tsv.4242"
  gone "a: the empty scratch folder is removed" "$HOME/himmel_tmp"
  gone "a: the reaper's log is removed" "$HOME/.himmel/tmp-reap.log"
  gone "a: the reaper's archives and empty folder are removed" "$HOME/.himmel/tmp-reap.log.d"
  gone "a: the reaper's last-run stamp is removed" "$HOME/.himmel/state/tmp-reap-last.json"
  gone "a: the reaper's permission is removed" "$HOME/.himmel/state/tmp-reap.go"
  gone "a: the reaper's pass count is removed" "$HOME/.himmel/state/tmp-reap.passes"
  gone "a: the fast program and its folder are removed" "$HOME/.himmel/phase"
  gone "a: the rest of a cut-off download is removed" "$HOME/.himmel/.program.aB1234"
  gone "a: the program's log files and their folder are removed" "$HOME/.himmel/log"
  gone "a: the settings files of the agent profiles and their folder are removed" "$HOME/.himmel/launch-profiles"
  if grep -q 'uv cache clean' "$X/un.out" && grep -q 'pre-commit clean' "$X/un.out" && grep -q 'uv tool uninstall' "$X/un.out"; then
    ok "a: the shared caches are named with the command that clears them"
  else bad "a: the shared caches are not named"; fi
fi

record_folder() {
  ( . "$R/scripts/lib/provenance.sh"
    prov_begin --writer himmelctl -- seed >/dev/null
    prov_record append line "$phi" --unit "$1" --post-text "$1" --scope user --class state --field "file_created=$2" >/dev/null
    prov_end ok >/dev/null ) || exit 1
}
folder_list() {
  phi="$HOME/.config/claude-glm/phi-roots"
  mkdir -p "${phi%/*}" || exit 1
}
uninstall_again() {
  ( cd "$X/home/proj" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un2.out" 2>&1 \
    || bad "second uninstall: $(tail -n 8 "$X/un2.out")"
}

shared_list() {
  folder_list
  printf '%s\n' "$X/mine" "$X/own vault" "$X/changed/" > "$phi"
  chmod 640 "$phi"
  record_folder "$X/own vault" false
  record_folder "$X/changed" false
}
own_list() {
  folder_list
  printf '%s\n' "$X/vault" > "$phi"
  record_folder "$X/vault" true
}
foreign_files() {
  own_leftovers
  shared_list
  printf 'mine\n' > "$X/home/proj/scripts/hooks/mine.sh"
  printf 'mine\n' > "$HOME/.himmel/cache/mine.txt"
  printf 'mine\n' > "$HOME/.local/state/himmel/mine.txt"
  printf 'mine\n' > "$HOME/himmel_tmp/mine.txt"
  printf 'mine\n' > "$HOME/.himmel/state/mine-built-tree"
  printf 'mine\n' > "$HOME/.himmel/state/external-refresh-2026-backup.tsv"
  printf 'mine\n' > "$HOME/himmel_tmp/locks/mine.lock"
  printf 'mine\n' > "$HOME/.himmel/tmp-reap.log.d/run.my-notes.gz"
  printf 'mine\n' > "$HOME/.himmel/phase/mine.txt"
  printf 'mine\n' > "$HOME/.himmel/phase/.new.my-own-notes"
  mkdir -p "$HOME/.himmel/phase/.call.my-notes" "$HOME/.himmel/phase/.call.$$.1" || exit 1
  printf 'mine\n' > "$HOME/.himmel/phase/.call.my-notes/mine.txt"
  printf 'mine\n' > "$HOME/.himmel/.program.aB1234/mine.txt"
  printf 'mine\n' > "$HOME/.himmel/log/mine.log"
  printf 'mine\n' > "$HOME/.himmel/launch-profiles/mine.txt"
  printf 'mine\n' > "$profile_mcp/mine.txt"
  mkdir -p "$HOME/.himmel/launch-profiles/my-profiles"
  printf 'mine\n' > "$HOME/.himmel/launch-profiles/my-profiles/chief.json"
  profile_file "" worker.json '{"b":2}'
  profile_edited="$profile_made/worker.json"
  printf '{"b":3}\n' > "$profile_edited"
  profile_file "" t3.json '{"c":4}'
  profile_t3="$profile_made/t3.json"
  mkdir -p "$HOME/.t3/userdata"
  printf '{"providerInstances":{"x":{"config":{"launchArgs":"--settings %s"}}}}\n' "$profile_t3" > "$HOME/.t3/userdata/settings.json"
  ln -s run.my-notes.gz "$HOME/.himmel/tmp-reap.log.d/run.12345678.gz"
}
new_case
if install_and_uninstall foreign_files; then
  there "b: a project folder with the user's file keeps it" "$X/home/proj/scripts/hooks/mine.sh"
  there "b: the cache folder keeps a foreign file" "$HOME/.himmel/cache/mine.txt"
  there "b: the state folder keeps a foreign file" "$HOME/.local/state/himmel/mine.txt"
  there "b: the scratch folder keeps a foreign file" "$HOME/himmel_tmp/mine.txt"
  gone "b: an empty folder beside them still goes" "$X/home/proj/scripts/afk"
  there "b: a file of the user's named like a stamp stays" "$HOME/.himmel/state/mine-built-tree"
  there "b: a user's copy of the retry rows stays" "$HOME/.himmel/state/external-refresh-2026-backup.tsv"
  there "b: the lock folder keeps a foreign file" "$HOME/himmel_tmp/locks/mine.lock"
  gone "b: the reaper's lock file beside it still goes" "$HOME/himmel_tmp/locks/tmp-reap-cadence.lock"
  gone "b: the reaper's archive beside other files goes" "$HOME/.himmel/tmp-reap.log.d/run.aB123456.gz"
  there "b: a user's file in the archive folder stays" "$HOME/.himmel/tmp-reap.log.d/run.my-notes.gz"
  gone "b: the fast program beside the user's file goes" "$HOME/.himmel/phase/himmel"
  there "b: the program's folder keeps a foreign file" "$HOME/.himmel/phase/mine.txt"
  there "b: a user's file named nearly like an unfinished one stays" "$HOME/.himmel/phase/.new.my-own-notes"
  gone "b: what a cut-off check left goes" "$HOME/.himmel/phase/.call.999999999.12345"
  gone "b: the file beside it goes" "$HOME/.himmel/phase/.call.999999999.12345.late"
  there "b: the folder of a check that still runs stays" "$HOME/.himmel/phase/.call.$$.1"
  there "b: a user's folder named nearly like a check's stays" "$HOME/.himmel/phase/.call.my-notes/mine.txt"
  gone "b: the log of composed profiles goes" "$HOME/.himmel/log/composed-profiles.jsonl"
  gone "b: the downloaded program beside the user's file goes" "$HOME/.himmel/.program.aB1234/himmel"
  there "b: the download folder keeps a foreign file" "$HOME/.himmel/.program.aB1234/mine.txt"
  gone "b: the program's log beside the user's file goes" "$HOME/.himmel/log/answered.log"
  there "b: the log folder keeps a foreign file" "$HOME/.himmel/log/mine.log"
  there "b: a link named like an archive stays" "$HOME/.himmel/tmp-reap.log.d/run.12345678.gz"
  gone "b: a profile's settings file beside the user's files goes" "$profile_dir"
  gone "b: a profile's server list beside the user's file goes" "$profile_mcp/chief.mcp.json"
  there "b: a user's file beside it stays" "$profile_mcp/mine.txt"
  there "b: the profiles' folder keeps a foreign file" "$HOME/.himmel/launch-profiles/mine.txt"
  there "b: a user's folder with a file of the same name stays" "$HOME/.himmel/launch-profiles/my-profiles/chief.json"
  there "b: a settings file the user changed stays" "$profile_edited"
  there "b: a settings file T3 Code still starts agents with stays" "$profile_t3"
  closing="$(sed -n '/^NOT touched/,$p' "$X/un.out")"
  if grep -qF -- "- $profile_edited" <<<"$closing" && grep -qF -- "- ${profile_t3%/*}" <<<"$closing"; then
    ok "b: both are named at the end"
  else bad "b: not named at the end: $closing"; fi
  if [ "$(cat "$phi")" = "$X/mine"$'\n'"$X/changed/" ]; then ok "b: only the line setup added to the protected folders goes"
  else bad "b: the list is now: $(cat "$phi")"; fi
  if grep -qF -- "- $phi" <<<"$(sed -n '/^NOT touched/,$p' "$X/un.out")"; then ok "b: a line the user changed is named at the end"
  else bad "b: the changed line is not named"; fi
  if [ -n "$(find "$phi" -perm 640)" ]; then ok "b: the list keeps its rights"; else bad "b: the rights of the list changed"; fi
  printf '%s\n' "$X/own vault" >> "$phi"
  uninstall_again
  if grep -qxF "$X/own vault" "$phi"; then ok "b: a line the user wrote after the uninstall stays"
  else bad "b: a second uninstall took the user's line"; fi
fi

unrecorded_list() {
  folder_list
  printf '%s\n' "$X/vault" > "$phi"
  rm -f "$HOME/.himmel/provenance.jsonl"
}
new_case
if install_and_uninstall unrecorded_list; then
  there "i: without an install record the list stays" "$phi"
  if grep -qF "$phi — no install record" "$X/un.out"; then ok "i: and is named"; else bad "i: the list is not named"; fi
fi

hourly_cleaner() {
  own_leftovers
  own_list
  mkdir -p "$X/cron-bin"
  cat > "$X/cron-bin/crontab" <<'EOF'
#!/bin/sh
[ "$1" = -l ] && echo "17 * * * * clean # HIMMEL-TmpReap"
EOF
  chmod +x "$X/cron-bin/crontab"
  STUB_BIN="$X/cron-bin"
}
new_case
if install_and_uninstall hourly_cleaner; then
  [ "$un_rc" -eq 0 ] || bad "j: uninstall rc $un_rc: $(tail -n 8 "$X/un.out")"
  there "j: a cleaner that stays in the crontab keeps its lock file" "$HOME/himmel_tmp/locks/tmp-reap-cadence.lock"
  gone "j: the cleaner's log still goes" "$HOME/.himmel/tmp-reap.log"
  gone "j: a list that himmel made goes when nothing else is in it" "$phi"
fi
STUB_BIN=""

linked_parent() {
  mkdir -p "$X/home/proj/elsewhere/afk"
  mv "$X/home/proj/scripts" "$X/scripts-aside"
  ln -s elsewhere "$X/home/proj/scripts"
  : > "$X/home/proj/elsewhere/run.12345678.gz"
  ln -s "$X/home/proj/elsewhere" "$HOME/.himmel/tmp-reap.log.d" || exit 1
  program_files "$HOME/aside"
  for folder in phase .program.aB1234 log; do ln -s "$HOME/aside/$folder" "$HOME/.himmel/$folder" || exit 1; done
  profile_files
  mv "$HOME/.himmel/launch-profiles" "$HOME/aside/launch-profiles" || exit 1
  ln -s "$HOME/aside/launch-profiles" "$HOME/.himmel/launch-profiles" || exit 1
}
new_case
if install_and_uninstall linked_parent; then
  there "d: an empty folder reached through a link stays" "$X/home/proj/elsewhere/afk"
  there "d: nothing behind a linked program folder is removed" "$HOME/aside/phase/himmel"
  there "d: nothing behind a linked download folder is removed" "$HOME/aside/.program.aB1234/himmel"
  there "d: nothing behind a linked log folder is removed" "$HOME/aside/log/answered.log"
  there "d: nothing behind a linked profiles folder is removed" "$HOME/aside/launch-profiles/${profile_dir##*/}/chief.json"
  there "d: uninstall leaves a linked archive folder alone" "$HOME/.himmel/tmp-reap.log.d/run.12345678.gz"
fi
fi

if [ "$part" = b ]; then
lost_record() {
  mkdir -p "$X/stuck-bin"
  cat > "$X/stuck-bin/jq" <<EOF
#!/bin/sh
case "\$*" in *made_dirs*) exit 1 ;; esac
exec $(command -v jq) "\$@"
EOF
  chmod +x "$X/stuck-bin/jq"
  STUB_BIN="$X/stuck-bin"
}
new_case
if install_and_uninstall lost_record; then
  if [ "$un_rc" -ne 0 ] && grep -q 'install record could not be read' "$X/un.out"; then
    ok "e: a record that cannot be read leaves the uninstall incomplete"
  else bad "e: rc $un_rc, no incomplete step for the record: $(tail -n 8 "$X/un.out")"; fi
fi
STUB_BIN=""

torn_record() {
  there "the install wrote its record" "$HOME/.himmel/provenance.jsonl"
  printf '{"torn' >> "$HOME/.himmel/provenance.jsonl"
}
new_case
if install_and_uninstall torn_record; then
  gone "f: a torn last line in the record does not keep the folders" "$X/home/proj/scripts/afk"
fi

update_logs() {
  mkdir -p "$HOME/.himmel/logs"
  : > "$HOME/.himmel/logs/himmel-update-20270102-081500.log"
  : > "$HOME/.himmel/logs/himmel-update-20270102-081500-4242.log"
  : > "$HOME/.himmel/logs/himmel-update-latest.log"
}
update_logs_and_mine() {
  update_logs
  : > "$HOME/.himmel/logs/himmel-update-my-notes.log"
  ln -s himmel-update-my-notes.log "$HOME/.himmel/logs/himmel-update-20270102-081501.log"
}
new_case
if install_and_uninstall update_logs; then
  there "g: the update's log stays without --purge-state" "$HOME/.himmel/logs/himmel-update-20270102-081500.log"
  there "g: its latest copy stays without --purge-state" "$HOME/.himmel/logs/himmel-update-latest.log"
fi
UN_FLAG=--purge-state
new_case
if install_and_uninstall update_logs; then
  gone "g: --purge-state removes the update's logs and their folder" "$HOME/.himmel/logs"
fi
new_case
if install_and_uninstall update_logs_and_mine; then
  gone "g: --purge-state removes the update's log beside the user's file" "$HOME/.himmel/logs/himmel-update-20270102-081500-4242.log"
  there "g: the user's file beside it stays" "$HOME/.himmel/logs/himmel-update-my-notes.log"
  there "g: a link named like a log stays" "$HOME/.himmel/logs/himmel-update-20270102-081501.log"
fi
UN_FLAG=""

stuck_folder() {
  own_leftovers
  mkdir -p "$X/stuck-bin"
  cat > "$X/stuck-bin/rmdir" <<EOF
#!/bin/sh
case "\$*" in *himmel_tmp) exit 1 ;; esac
exec $(command -v rmdir) "\$@"
EOF
  chmod +x "$X/stuck-bin/rmdir"
  STUB_BIN="$X/stuck-bin"
}
new_case
if install_and_uninstall stuck_folder; then
  if [ "$un_rc" -ne 0 ] && grep -q 'himmel_tmp could not be removed' "$X/un.out"; then
    ok "c: a folder that cannot be removed leaves the uninstall incomplete"
  else bad "c: rc $un_rc, no incomplete step for the folder: $(tail -n 8 "$X/un.out")"; fi
fi
fi

echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
