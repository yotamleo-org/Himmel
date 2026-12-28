#!/usr/bin/env bash
# Promise: an uninstall in one project is not halted by another project's install.
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; }
gone() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1: still there: $2"; fi; }
same() { if cmp -s "$2" "$3"; then ok "$1"; else bad "$1: $3 differs from $2"; fi; }
unwired() { if ! grep -q 'scripts/hooks/' "$2"; then ok "$1"; else bad "$1: hooks left in $2"; fi; }

commit_all() {
  git -C "$1" add -A || return 1
  git -C "$1" -c user.email=t@t -c user.name=t commit -q --no-verify -m fixture
}

new_case() {
  X="$(mktemp -d "$TMP/two.XXXXXX")" || exit 1
  new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
  A="$X/home/proj"
  B="$X/home/proj-b"
  commit_all "$A" || { echo "fixture commit failed" >&2; exit 1; }
  mkdir -p "$B/.claude" "$X/home/.hermes"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' > "$B/.claude/settings.json"
  git -C "$B" init -q -b main || exit 1
  commit_all "$B" || { echo "fixture commit failed" >&2; exit 1; }
  printf 'mine: true\n' > "$X/home/.hermes/config.yaml"
  cp "$X/home/.hermes/config.yaml" "$X/hermes.before"
  fixture_env
  unset XDG_STATE_HOME
}

install_into() {
  ( cd "$1" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$1" </dev/null ) > "$X/adopt.out" 2>&1 \
    || { bad "install into $1: $(tail -n 3 "$X/adopt.out")"; return 1; }
}

uninstall_from() {
  un_rc=0
  ( cd "$1" && env HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 \
    || un_rc=$?
}

complete() {
  if [ "$un_rc" -eq 0 ] && grep -q '^Uninstall complete\.' "$X/un.out"; then ok "$1"
  else bad "$1: rc $un_rc: $(tail -n 8 "$X/un.out")"; fi
}

case_a() {
  new_case
  if install_into "$A"; then
    uninstall_from "$A"
    complete "a: the first project uninstalls"
    if install_into "$B"; then
      uninstall_from "$B"
      complete "a: the second project, installed later, uninstalls"
      gone "a: the second project's files are gone" "$B/scripts/check-ci.sh"
      unwired "a: the second project is unwired" "$B/.claude/settings.json"
      same "a: the user's Hermes is unchanged" "$X/hermes.before" "$X/home/.hermes/config.yaml"
    fi
  fi
  echo DONE
}

case_b() {
  new_case
  if install_into "$A" && install_into "$B"; then
    uninstall_from "$B"
    complete "b: with two projects installed, the second uninstalls first"
    uninstall_from "$A"
    complete "b: then the first uninstalls"
    gone "b: the first project's files are gone" "$A/scripts/check-ci.sh"
    gone "b: the second project's files are gone" "$B/scripts/check-ci.sh"
    unwired "b: the first project is unwired" "$A/.claude/settings.json"
    unwired "b: the second project is unwired" "$B/.claude/settings.json"
    same "b: the user's Hermes is unchanged" "$X/hermes.before" "$X/home/.hermes/config.yaml"
  fi
  echo DONE
}

case_c() {
  new_case
  printf 'node_modules\n' > "$A/.gitignore"
  cp "$A/.gitignore" "$X/gitignore.before"
  commit_all "$A" || { echo "fixture commit failed" >&2; exit 1; }
  if install_into "$A" && install_into "$B"; then
    uninstall_from "$B"
    if [ "$un_rc" -eq 2 ]; then ok "c: a file still to restore elsewhere leaves the run incomplete"
    else bad "c: rc $un_rc: $(tail -n 8 "$X/un.out")"; fi
    if grep -q '^\[8/8\]' "$X/un.out" && ! grep -qE 'Halted at|skipped \(halted|halts every later one' "$X/un.out"; then
      ok "c: the later steps ran"
    else bad "c: the run halted: $(grep -E 'Halted at|halted' "$X/un.out" | head -n 3)"; fi
    if [ -n "$(find "$HOME/.himmel/provenance-backups" -type f 2>/dev/null)" ]; then ok "c: the backup is kept"
    else bad "c: the backup is gone"; fi
    cmd="$(sed -n 's/.*is still to restore — run: //p' "$X/un.out" | head -n 1)"
    case "$cmd" in
      "cd $A && "*) ok "c: the other project's folder is named with the command" ;;
      *) bad "c: no command for $A: [$cmd]" ;;
    esac
    if [ -n "$cmd" ]; then
      un_rc=0
      ( cd "$B" && bash -c "$cmd" </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
      complete "c: the named command completes"
      same "c: the first project's file is restored" "$X/gitignore.before" "$A/.gitignore"
    fi
  fi
  echo DONE
}

for c in a b c; do "case_$c" > "$TMP/$c.out" 2>&1 & done
wait
failed=0
for c in a b c; do
  cat "$TMP/$c.out"
  grep -qx DONE "$TMP/$c.out" || { bad "$c: the case did not reach its end"; failed=$((failed + 1)); }
  failed=$((failed + $(grep -c '^FAIL ' "$TMP/$c.out")))
done
echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
