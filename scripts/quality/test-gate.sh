#!/usr/bin/env bash
# test-gate.sh: the quality gate in a project that installed Himmel.
# Promise: only commands that are green on the main branch are kept, and only when the user says yes in a terminal; a red lint or test gives a red note for exactly that commit; the uninstall takes program and commands away.
set -u
# shellcheck source=scripts/tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/testlib-adopt-sequences.sh"

BAD=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; BAD=1; }

X="$(mktemp -d "$TMP/gate.XXXXXX")" || exit 1
new_fixture "$X" || fail "fixture setup failed"
P="$X/home/proj"
cat > "$P/lint.sh" <<'S'
[ "$1" = "two words" ] || exit 9
! grep -n 'BAD LINT' app.txt
S
cat > "$P/some.sh" <<'S'
for f in "$@"; do
  [ -f "$f" ] || { echo "no file $f"; exit 9; }
  ! grep -n 'BAD TEST' "$f" || exit 1
done
S
echo one > "$P/app.txt"
if ! { git -C "$P" config user.email t@t && git -C "$P" config user.name t && git -C "$P" add -A && git -C "$P" commit -q -m fixture \
  && echo two >> "$P/app.txt" && git -C "$P" commit -qam second; }; then fail "fixture commits"; fi
[ -e "$X/bin/node" ] || ln -s "$REALNODE" "$X/bin/node" || fail "fixture node"
[ -e "$X/bin/npm" ] || { printf '#!/bin/sh\nexit 0\n' > "$X/bin/npm" && chmod 755 "$X/bin/npm"; } || fail "fixture npm"
link_hermetic_tool ps "$X/bin" || fail "fixture ps"
fixture_env
( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" --commit-install </dev/null ) > "$X/adopt.out" 2>&1 || fail "install: $(tail -n 4 "$X/adopt.out")"
[ -f "$P/scripts/quality/gate.py" ] || { bad "the install brings the gate"; exit 1; }
ok "the install brings the gate"

printf '#!/bin/sh\nexec node "%s/scripts/himmelctl/bin.js" "$@"\n' "$R" > "$X/bin/himmelctl"
cat > "$X/bin/gitleaks" <<'S'
#!/bin/sh
[ "$1 $2" != "git --help" ] || exit "$(cat "$0.old" 2>/dev/null || echo 0)"
[ ! -f "$0.old" ] || [ "$1" = detect ] || exit 9
for a in "$@"; do case "$a" in --log-opts=*) range="${a#--log-opts=}" ;; esac; done
[ -n "$range" ] || exit 0
! git log -p "$range" | grep 'PLANTED VALUE'
S
chmod 755 "$X/bin/himmelctl" "$X/bin/gitleaks"

gate() { ( cd "$P" && python3 scripts/quality/gate.py "$@" </dev/null ) > "$X/out" 2>&1; }
says() {
  local what="$1" want="$2" text="$3" rc; shift 3
  gate "$@"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" "$X/out"; then ok "$what"; else bad "$what (exit $rc): $(tail -n 4 "$X/out")"; fi
}
accept_in_terminal() {
  ( cd "$P" && PTY_INPUT="$1
" python3 "$R/scripts/himmelctl/test/pty-run.py" 120 python3 scripts/quality/gate.py accept "$X/settings.json" ) > "$X/out" 2>&1
}
change_on_top_of_good() {
  if ! { git -C "$P" checkout -q -b "$1" good && printf '%s\n' "$2" >> "$P/app.txt" && git -C "$P" commit -qam "chore: $1"; }; then fail "fixture change $1"; fi
}

says "without a choice there are no commands" 0 '{}' settings
cat > "$X/settings.json" <<'J'
{"setup": "echo yes > installed", "lint": "bash lint.sh \"two words\"", "tests": "test -f not-there", "change_tests": "bash some.sh {files}"}
J
echo '{"lint": "bash lint.sh # all"}' > "$X/odd.json"
says "a command that the settings cannot hold is refused at once" 2 'cannot be kept as a setting' try "$X/odd.json"
says "what is red on the main branch is named" 0 'tests: RED' try "$X/settings.json"
says "outside a terminal nothing is kept" 3 'only the user keeps these commands' accept "$X/settings.json"
says "and no command is set" 0 '{}' settings
rm -f "$P/.git/himmel-gate/try.log"
if accept_in_terminal n; then bad "a no ends like a yes"; fi
if [ -e "$P/.git/himmel-gate/try.log" ]; then bad "the commands ran before the yes"; else ok "after a no none of the commands ran"; fi
says "after a no there is no command" 0 '{}' settings
accept_in_terminal y || bad "a yes keeps the commands: $(tail -n 5 "$X/out")"
says "the commands are kept word for word, without the red one" 0 '{"setup": "echo yes > installed", "lint": "bash lint.sh \"two words\"", "change_tests": "bash some.sh {files}"}' settings
if [ "$(git -C "$P" worktree list | wc -l | tr -d ' ')" = 1 ]; then ok "the try leaves no worktree behind"; else bad "left: $(git -C "$P" worktree list)"; fi
if ! { git -C "$P" checkout -q -b settings && git -C "$P" add -A && git -C "$P" commit -q -m "chore: settings" && git -C "$P" checkout -q main && git -C "$P" merge -q --ff-only settings; }; then fail "fixture settings commit"; fi

says "the main branch itself is no change" 2 'on the main branch already' run
if ! { git -C "$P" checkout -q -b good && echo new > "$P/a new {base} file.txt" && echo new > "$P/ first.txt" && git -C "$P" add -A && git -C "$P" commit -q -m "chore: a file with spaces in its name"; }; then fail "fixture change good"; fi
says "a commit that never ran has no result" 1 'did not go through the quality gate' check
says "a good change is green" 0 'is green' run
echo 1 > "$X/bin/gitleaks.old"
says "an older gitleaks finds the same" 0 'is green' run
rm "$X/bin/gitleaks.old"
says "its note says so" 0 'is green: secrets, lint, change_tests' check
change_on_top_of_good lint 'BAD LINT'
says "the green note does not count for the next commit" 1 'did not go through the quality gate' check
says "a red lint is red" 1 'RED: lint' run
says "its note says so too" 1 'is red: lint' check
if ( cd "$P" && HIMMEL_GATE_LINT=true python3 scripts/quality/gate.py run ) > "$X/out" 2>&1; then bad "a variable of the session replaces the lint"; else ok "a variable of the session replaces no command"; fi
echo 'bash() { return 0; }' > "$X/startup.sh"
if ( cd "$P" && BASH_ENV="$X/startup.sh" python3 scripts/quality/gate.py run ) > "$X/out" 2>&1; then bad "a start-up file of the session makes red commands green"; else ok "a start-up file of the session changes no result"; fi
git -C "$P" checkout -q good || fail "fixture back to the good change"
mkdir -p "$X/elsewhere" && echo 'HIMMEL_GATE_TESTS=true' > "$X/elsewhere/himmel.conf"
( cd "$P" && HIMMEL_CONFIG_DIR="$X/elsewhere" python3 scripts/quality/gate.py run ) > "$X/out" 2>&1
says "a result made with settings from elsewhere does not count" 1 'the commands of the gate changed' check
change_on_top_of_good tests 'BAD TEST'
says "a red test is red" 1 'RED: change_tests' run
change_on_top_of_good value 'PLANTED VALUE'
says "a secret is red" 1 'RED: secrets' run
if ! { git -C "$P" checkout -q -b only-deletes main && git -C "$P" rm -q app.txt && git -C "$P" commit -q -m "chore: only deletes"; }; then fail "fixture change that deletes"; fi
says "a change that only deletes, without a command for all tests, is not called green" 1 'only deletes files' run
if ! { git -C "$P" checkout -q -b many main && mkdir "$P/many" && ( cd "$P/many" && python3 -c 'for n in range(900): open(f"{n:0150d}.txt", "w").close()' ) && git -C "$P" add -A && git -C "$P" commit -q -m "chore: many files"; }; then fail "fixture change with many files"; fi
says "so is a change with more files than one command can take" 1 'or it has too many' run
git -C "$P" checkout -q value || fail "fixture back to the last change"
echo loose >> "$P/app.txt"
says "what is not committed is not looked at" 2 'not committed' run
git -C "$P" commit -qam "chore: loose" || fail "fixture last commit"

( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks --purge-state </dev/null ) > "$X/un.out" 2>&1 || bad "uninstall: $(tail -n 4 "$X/un.out")"
if [ ! -e "$P/scripts/quality/gate.py" ] && [ ! -e "$P/.git/himmel-gate" ] && ! grep -qs HIMMEL_GATE "$P/.himmel/project.conf"; then ok "the uninstall takes the gate and its commands away"
else bad "left after the uninstall: $(ls "$P/scripts/quality" "$P/.himmel" 2>&1)"; fi
exit "$BAD"
