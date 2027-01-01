#!/usr/bin/env bash
# Promise: an uninstall in one project is not halted by another project's install.
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; }
gone() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1: still there: $2"; fi; }
same() { if cmp -s "$2" "$3"; then ok "$1"; else bad "$1: $3 differs from $2"; fi; }
unwired() { if [ ! -f "$2" ]; then bad "$1: missing: $2"; elif ! grep -q 'scripts/hooks/' "$2"; then ok "$1"; else bad "$1: hooks left in $2"; fi; }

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
  ( cd "$1" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 \
    || un_rc=$?
}

complete() {
  if [ "$un_rc" -eq 0 ] && grep -q '^Uninstall complete\.' "$X/un.out"; then ok "$1"
  else bad "$1: rc $un_rc: $(tail -n 8 "$X/un.out")"; fi
}

review_settings() { git -C "$1" config --local --list | grep -c '^himmel\.code'; }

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
    git -C "$A" config user.name mine
    for p in "$A" "$B"; do git -C "$p" config himmel.codeReview off; git -C "$p" config himmel.codeReviewJudge never; git -C "$p" config himmel.coderabbit true; git -C "$p" config himmel.coderabbitRequired true; done
    ( cd "$B" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --dry-run --skip-tasks </dev/null ) > "$X/dry.out" 2>&1
    if [ "$(grep -c 'DRY: would remove the setting himmel\.' "$X/dry.out")" -eq 4 ] && [ "$(review_settings "$B")" -eq 4 ]; then ok "b: the preview names the four code review settings and keeps them"
    else bad "b: the preview on the code review settings: $(grep 'himmel\.code' "$X/dry.out" | head -n 4)"; fi
    uninstall_from "$B"
    complete "b: with two projects installed, the second uninstalls first"
    if [ "$(review_settings "$B")" -eq 0 ] && [ "$(review_settings "$A")" -eq 4 ]; then ok "b: its code review settings are gone, the first project's stay"
    else bad "b: code review settings left: $(review_settings "$B") in the second, $(review_settings "$A") in the first"; fi
    uninstall_from "$A"
    complete "b: then the first uninstalls"
    if [ "$(review_settings "$A")" -eq 0 ] && [ "$(git -C "$A" config user.name)" = mine ]; then ok "b: the first project's are gone too, the user's own line stays"
    else bad "b: git settings of the first project: $(git -C "$A" config --local --list | grep -E '^(himmel|user)\.')"; fi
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
  printf 'node_modules\n' > "$A/.worktreeinclude"
  cp "$A/.worktreeinclude" "$X/worktreeinclude.before"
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
      same "c: the first project's file is restored" "$X/worktreeinclude.before" "$A/.worktreeinclude"
    fi
  fi
  echo DONE
}

case_d() {
  new_case
  T="$X/home/scripts/my-tool"
  cat > "$X/bin/pre-commit" <<'STUB'
#!/bin/sh
type=pre-commit
[ "${2:-}" != --hook-type ] || type=$3
hook=$(git rev-parse --git-path "hooks/$type") || exit 1
if grep -q 'File generated by pre-commit' "$hook" 2>/dev/null; then rm "$hook"; fi
STUB
  chmod 755 "$X/bin/pre-commit"
  git -C "$X/home" init -q -b main || exit 1
  mkdir -p "$X/home/.git/hooks" "$T/.claude"
  printf '#!/bin/sh\n# File generated by pre-commit\nexit 0\n' > "$X/home/.git/hooks/pre-commit"
  chmod 755 "$X/home/.git/hooks/pre-commit"
  cp "$X/home/.git/hooks/pre-commit" "$X/parent-hook.before"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' > "$T/.claude/settings.json"
  printf 'node_modules\n' > "$T/.worktreeinclude"
  cp "$T/.worktreeinclude" "$X/worktreeinclude.before"
  git -C "$T" init -q -b main || exit 1
  commit_all "$T" || { echo "fixture commit failed" >&2; exit 1; }
  if install_into "$T" && install_into "$B"; then
    uninstall_from "$B"
    cmd="$(sed -n 's/.*is still to restore — run: //p' "$X/un.out" | head -n 1)"
    case "$cmd" in
      "cd $T && "*) ok "d: below a folder named scripts, the command names the project" ;;
      *) bad "d: no command for $T: [$cmd]" ;;
    esac
    if [ -n "$cmd" ]; then
      un_rc=0
      ( cd "$B" && bash -c "$cmd" </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
      complete "d: the named command completes"
      same "d: the project's file is restored" "$X/worktreeinclude.before" "$T/.worktreeinclude"
      same "d: the parent repository's hook is still there" "$X/parent-hook.before" "$X/home/.git/hooks/pre-commit"
    fi
  fi
  echo DONE
}

for c in a b c d; do "case_$c" > "$TMP/$c.out" 2>&1 & done
wait
failed=0
for c in a b c d; do
  cat "$TMP/$c.out"
  grep -qx DONE "$TMP/$c.out" || { bad "$c: the case did not reach its end"; failed=$((failed + 1)); }
  failed=$((failed + $(grep -c '^FAIL ' "$TMP/$c.out")))
done
echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
