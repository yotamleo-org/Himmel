#!/usr/bin/env bash
# Promise: an uninstall in one project is not halted by another project's install, and with --project it touches that project only.
set -u
PART=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b|c) PART="$2" ;;
    *) echo "test-uninstall-two-projects.sh: --part takes a, b or c" >&2; exit 1 ;;
  esac
fi
case "$PART" in
  a) cases='a b c' ;;
  b) cases='d e h' ;;
  c) cases='f g i' ;;
esac
set --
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

files_of() { ( cd "$1" && find . -type f ! -path './.git/objects/*' ! -path './.git/logs/*' ! -path './.git/index' "${@:2}" -exec sha256sum {} + | sort -k2 ); }

case_e() {
  new_case
  if install_into "$A" && install_into "$B"; then
    git -C "$A" config user.name mine
    for p in "$A" "$B"; do git -C "$p" config himmel.codeReview off; git -C "$p" config himmel.codeReviewJudge never; git -C "$p" config himmel.coderabbit true; git -C "$p" config himmel.coderabbitRequired true; done
    shared="$A/.claude/settings.local.json"
    if jq -e '.extraKnownMarketplaces.himmel' "$shared" >/dev/null 2>&1; then ok "e: the install wrote its plugin sources"; else bad "e: no plugin source in $(cat "$shared" 2>&1)"; fi
    jq '.extraKnownMarketplaces.mine = {"source": {"source": "github", "repo": "me/mine"}}' "$shared" > "$X/s" && mv "$X/s" "$shared"
    files_of "$B" > "$X/b.installed"
    files_of "$X/home" ! -path "./proj/*" ! -path "./proj-b/*" ! -path './.himmel/provenance*' ! -path '*/locks/*' > "$X/home.installed"
    un_rc=0
    ( cd "$A" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --dry-run </dev/null ) > "$X/dry.out" 2>&1 || un_rc=$?
    if [ -s "$X/b.installed" ] && [ -s "$X/home.installed" ]; then ok "e: the file lists are there"; else bad "e: an empty file list compares nothing"; fi
    if [ "$un_rc" -eq 0 ]; then ok "e: the preview completes"; else bad "e: preview rc $un_rc: $(tail -n 5 "$X/dry.out")"; fi
    if [ -f "$A/scripts/check-ci.sh" ]; then ok "e: the preview removes nothing"; else bad "e: the preview removed a file"; fi
    if [ "$(grep -c 'DRY: would remove the setting himmel\.' "$X/dry.out")" -eq 4 ] && [ "$(review_settings "$A")" -eq 4 ]; then ok "e: the preview names the four code review settings and keeps them"
    else bad "e: the preview on the code review settings: $(grep 'himmel\.code' "$X/dry.out" | head -n 4)"; fi
    un_rc=0
    ( cd "$A" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --yes </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
    if [ "$un_rc" -eq 0 ] && grep -q '^Done: himmel is out of this project' "$X/un.out"; then ok "e: one project is taken out"
    else bad "e: rc $un_rc: $(grep -E '^  - |NOT touched|ERROR|WARN' "$X/un.out" | head -n 8)"; fi
    gone "e: its copied files are gone" "$A/scripts/check-ci.sh"
    unwired "e: its settings are unwired" "$A/.claude/settings.json"
    if jq -e '.extraKnownMarketplaces == {"mine": {"source": {"source": "github", "repo": "me/mine"}}}' "$shared" >/dev/null 2>&1; then ok "e: only himmel's plugin source left its settings"
    else bad "e: plugin sources: $(cat "$shared" 2>&1)"; fi
    files_of "$B" > "$X/b.after"
    same "e: the other project has the same files" "$X/b.installed" "$X/b.after"
    files_of "$X/home" ! -path "./proj/*" ! -path "./proj-b/*" ! -path './.himmel/provenance*' ! -path '*/locks/*' > "$X/home.after"
    same "e: the home folder has the same files" "$X/home.installed" "$X/home.after"
    if grep -qE 'manifest class|telegram|NEVER' "$X/un.out"; then bad "e: the output speaks of parts that stay: $(grep -E 'manifest class|telegram|NEVER' "$X/un.out" | head -n 3)"
    else ok "e: the output speaks of this project only"; fi
    if [ "$(review_settings "$A")" -eq 0 ] && [ "$(git -C "$A" config user.name)" = mine ]; then ok "e: its code review settings are gone, the user's own line stays"
    else bad "e: git settings left: $(git -C "$A" config --local --list | grep -E '^(himmel|user)\.')"; fi
    if [ "$(review_settings "$B")" -eq 4 ]; then ok "e: the other project keeps its code review settings"; else bad "e: the other project lost code review settings"; fi
    uninstall_from "$B"
    complete "e: the whole uninstall still completes from the other project"
    gone "e: and takes its files out" "$B/scripts/check-ci.sh"
  fi
  un_rc=0
  ( cd "$A" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --purge-state --yes </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
  if [ "$un_rc" -eq 2 ]; then ok "e: one project and the operator's state together are refused"; else bad "e: --project --purge-state rc $un_rc"; fi
  echo DONE
}

case_f() {
  local inner shared
  new_case
  inner="$A/inner"
  mkdir -p "$inner" && git -C "$inner" init -q -b main || exit 1
  printf 'inner\n' > "$inner/readme"
  commit_all "$inner" || { echo "fixture commit failed" >&2; exit 1; }
  if install_into "$A" && install_into "$inner"; then
    shared="$A/.claude/settings.local.json"
    jq '.extraKnownMarketplaces.himmel = {"source": {"source": "directory", "path": "/my/fork/marketplace"}}' "$shared" > "$X/s" && mv "$X/s" "$shared"
    files_of "$inner" > "$X/inner.installed"
    mkdir -p "$A/sub"
    git -C "$B" worktree add -q "$X/linked" -b linked || exit 1
    files_of "$A" > "$X/a.installed"
    for from in "$A/sub" "$X/linked"; do
      main="$A"; [ "$from" = "$A/sub" ] || main="$B"
      un_rc=0
      ( cd "$from" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --yes </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
      if [ "$un_rc" -eq 2 ] && grep -qF "cd \"$(cd "$main" && pwd -P)\"" "$X/un.out"; then ok "f: from ${from##*/} it is refused and names the project's folder"
      else bad "f: from ${from##*/} rc $un_rc: $(tail -n 3 "$X/un.out")"; fi
    done
    files_of "$A" > "$X/a.after"
    same "f: the refused runs changed nothing" "$X/a.installed" "$X/a.after"
    un_rc=0
    ( cd "$A" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --yes </dev/null ) > "$X/un.out" 2>&1 || un_rc=$?
    if [ "$un_rc" -eq 0 ] && grep -q '^Done: himmel is out of this project' "$X/un.out"; then ok "f: a project with another project inside is taken out"
    else bad "f: rc $un_rc: $(grep -E '^  - |NOT touched|ERROR|WARN' "$X/un.out" | head -n 8)"; fi
    gone "f: its copied files are gone" "$A/scripts/check-ci.sh"
    files_of "$inner" > "$X/inner.after"
    if [ -f "$inner/scripts/check-ci.sh" ]; then ok "f: the project inside has its files"; else bad "f: the project inside lost its files"; fi
    same "f: the project inside is unchanged" "$X/inner.installed" "$X/inner.after"
    if jq -e '.extraKnownMarketplaces == {"himmel": {"source": {"source": "directory", "path": "/my/fork/marketplace"}}}' "$shared" >/dev/null 2>&1; then ok "f: a source the user put in under the same name stays"
    else bad "f: plugin sources: $(cat "$shared" 2>&1)"; fi
    mkdir "$X/away" && mv "$X/home/.himmel/provenance"* "$X/away/"
    ( cd "$inner" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --project --yes </dev/null ) > "$X/un.out" 2>&1
    if grep -q 'kept (no ledger): plugins of this project' "$X/un.out" && ! grep -q 'uninstall-plugins.sh' "$X/un.out"; then ok "f: without the install record no plugin of the computer is offered for removal"
    else bad "f: without the install record: $(grep -iE 'plugin' "$X/un.out" | head -n 4)"; fi
  fi
  echo DONE
}

case_g() {
  new_case
  if install_into "$A" && install_into "$B"; then
    local="$B/.claude/settings.local.json"
    jq --arg p "$R/marketplace" '.extraKnownMarketplaces.himmel.source = {source: "directory", path: $p}' "$local" > "$X/local.json" && cp "$X/local.json" "$local"
    bash "$R/scripts/lib/seed-worktree-local.sh" --strip "$B" || bad "g: the plugin sources could not be taken out of the second project"
    if jq -e '.extraKnownMarketplaces.himmel' "$local" >/dev/null 2>&1; then bad "g: a plugin source is still in $local"; else ok "g: the second project's plugin sources are out"; fi
    uninstall_from "$A"
    complete "g: an uninstall after one project was taken out runs to its end"
    if [ ! -e "$local" ] || jq -e '(.extraKnownMarketplaces // {}) == {}' "$local" >/dev/null; then ok "g: no plugin source of himmel is left in the second project"; else bad "g: plugin sources left: $(jq -c . "$local")"; fi
  fi
  echo DONE
}

case_h() {
  new_case
  if install_into "$A" && install_into "$B"; then
    local="$B/.claude/settings.local.json"
    jq 'del(.extraKnownMarketplaces.himmel) | .extraKnownMarketplaces["openai-codex"].source.url = "https://example.invalid/mine.git" | .extraKnownMarketplaces["claude-plugins-official"].autoUpdate = false' "$local" > "$X/local.json" && cp "$X/local.json" "$local"
    uninstall_from "$A"
    if [ "$(jq -cS '.extraKnownMarketplaces | map_values([.source.url, .autoUpdate])' "$local")" = '{"claude-plugins-official":["anthropics/claude-plugins-official",false],"openai-codex":["https://example.invalid/mine.git",true]}' ]; then ok "h: the plugin sources the user changed stay"; else bad "h: sources in the second project: $(jq -c . "$local")"; fi
    if grep -F "$local" "$X/un.out" | grep -F /extraKnownMarketplaces > "$X/named"; then ok "h: and they are named"; else bad "h: the changed plugin sources are not named: $(tail -n 8 "$X/un.out")"; fi
    if grep -F "removed the plugin sources himmel added from $local" "$X/un.out"; then bad "h: it says a plugin source is gone, and none is"; else ok "h: and none is called removed"; fi
  fi
  echo DONE
}

case_i() {
  new_case
  if install_into "$A" && install_into "$B"; then
    local="$A/.claude/settings.local.json"
    jq 'del(.extraKnownMarketplaces.himmel)' "$local" > "$X/local.json" && cp "$X/local.json" "$local"
    uninstall_from "$B"
    complete "i: an uninstall after the first of two projects was taken out runs to its end"
    if [ ! -e "$local" ] || jq -e '(.extraKnownMarketplaces // {}) == {}' "$local" >/dev/null; then ok "i: no plugin source of himmel is left in the first project"; else bad "i: plugin sources left: $(jq -c . "$local")"; fi
  fi
  echo DONE
}

for c in $cases; do "case_$c" > "$TMP/$c.out" 2>&1 & done
wait
failed=0
for c in $cases; do
  cat "$TMP/$c.out"
  grep -qx DONE "$TMP/$c.out" || { bad "$c: the case did not reach its end"; failed=$((failed + 1)); }
  failed=$((failed + $(grep -c '^FAIL ' "$TMP/$c.out")))
done
echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
