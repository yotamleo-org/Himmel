#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# shellcheck disable=SC2016  # fixture suite bodies are single-quoted on purpose: their $vars must stay literal
# Hermetic test for scripts/cr/impacted-suites.sh.
# Platform guard: POSIX bash 3.2+.
# Exit: 0 — all cases passed; 1 — at least one failed; 2 — unknown --part.
set -uo pipefail
impacted_part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b) impacted_part="$2" ;;
        *) echo "test-impacted-suites.sh: --part takes a or b" >&2; exit 2 ;;
    esac
    shift 2
fi
_part() { [ "$impacted_part" = "$1" ]; }
unset SUITE_LOCK_WAIT HIMMEL_FAST_LOCAL_SLOTS
export HIMMEL_FAST_LOCAL_CLOSURE=1
export HIMMEL_IMPACTED_MEMO=0

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
IS="$REPO_ROOT/scripts/cr/impacted-suites.sh"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

if [ ! -f "$IS" ]; then
    fail "impacted-suites.sh not found at $IS"
    echo "FAIL: $failures case(s) failed"
    exit 1
fi

SHD=""
FX="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX"' EXIT

mkf() { mkdir -p "$FX/$(dirname "$1")"; printf '%s\n' "${2:-# $1}" > "$FX/$1"; }
(
    fixture_enter_git_init_dir "$FX" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkf scripts/machine-setup/uninstall-plugins.sh
mkf scripts/machine-setup/install.sh
mkf scripts/uninstall.sh
mkf scripts/test-uninstall.sh 'bash "$d/machine-setup/uninstall-plugins.sh"; bash "$d/uninstall.sh"'
mkf scripts/test-other.sh 'bash "$d/uninstall.sh"'
mkf scripts/test-wrapper.sh 'bash "$d/test-other.sh"'
mkf scripts/test-installer.sh 'bash "$d/machine-setup/install.sh"'
mkf scripts/lanes/tests/plugins.test.mjs "run('uninstall-plugins.sh');"
mkf .claude/commands/pr-check.md
mkf scripts/test-cmd.sh 'grep -q "/pr-check" x'
mkf scripts/test-clean-cmd.sh 'grep -q "/pr-check_extra" x'
mkf docs/foo/README.md
mkf scripts/test-readme-foo.sh 'grep -q foo/README.md x'
mkf scripts/test-readme-bare.sh 'grep -q README.md x'
mkf package.json '{}'
mkf scripts/test-pkg.sh 'grep -q "$root/package.json" x'
mkf scripts/eval/guard-corpus/diff
mkf scripts/test-diff-word.sh 'diff -u a b'
mkf scripts/test-guard-corpus.sh 'bash "$d/eval/guard-corpus/diff"'
mkf scripts/test-diff-fullpath.sh 'bash scripts/eval/guard-corpus/diff'
mkf scripts/test-diff-var.sh 'DIFF="$HERE/diff"'
mkf scripts/claude-fake
mkf scripts/test-claude-fake.sh "launcher=path.join(scripts,'claude-fake')"
mkf scripts/test-diff-source.sh 'cd eval/guard-corpus && source diff'
mkf scripts/test-diff-dot.sh 'cd eval/guard-corpus && . "diff"'
mkf scripts/test-diff-directive.sh '# shellcheck source=diff'
mkf scripts/test-diff-dashdash.sh 'cd eval/guard-corpus && source -- diff'
mkf scripts/q/'we"ird.sh'
mkf scripts/test-q-dquote.sh 'bash "$d/q/we"ird.sh'
mkf scripts/q/'back\slash.sh'
mkf scripts/test-q-backslash.sh 'bash "$d/q/back\slash.sh"'
mkf scripts/q/$'ta\tb.sh'
mkf scripts/test-q-tab.sh $'bash "$d/q/ta\tb.sh"'
mkf scripts/test-diff-plain.sh 'cd eval/guard-corpus && diff a b'
mkf scripts/test-diff-prose.sh '# the source diff is shown below'
mkf scripts/diff-helper.sh 'cd eval/guard-corpus && source diff'
mkf scripts/test-diff-helper.sh 'bash "$d/diff-helper.sh"'
mkf scripts/hooks/block-foo-guard.sh
mkf scripts/test-stem-ext.sh 'guard_rc block-foo-guard "x"'
mkf scripts/test-stem-longer.sh 'guard_rc block-foo-guard-extra "x"'
mkf scripts/test-stem-dotted.sh 'x=block-foo-guard.bak'
mkf scripts/lib/my_helper.sh
mkf scripts/test-stem-underscore.sh 'use my_helper here'
mkf scripts/hooks/gate.sh
mkf scripts/test-stem-word.sh 'open the gate now'
mkf scripts/test-stem-gate-full.sh 'bash scripts/hooks/gate.sh'
mkf scripts/test-stem-lead.sh 'guard_rc x-block-foo-guard "x"'
mkf scripts/hooks/a+b-c.sh
mkf scripts/test-stem-plus.sh 'guard_rc a+b-c "x"'
mkf scripts/test-stem-plus-wild.sh 'guard_rc aab-c "x"'
mkf scripts/lib/clo-lib.sh
mkf scripts/hooks/block-clo-hook.sh 'source "$d/lib/clo-lib.sh"'
mkf scripts/test-clo-stem.sh 'guard_rc block-clo-hook "x"'
mkf scripts/lib/caps-lib.sh
mkf scripts/handover/chief/chief-fx.sh '. "$HERE/../../lib/caps-lib.sh"'
mkf scripts/handover/chief/test-chief-fx.sh 'C="$fixture_repo/scripts/handover/chief/chief-fx.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: base"

change() {
    printf '# changed\n' >> "$FX/$1" || return 1
    git -C "$FX" add -A || return 1
    git -C "$FX" commit -q -m "fix: change $1" || return 1
    range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
}
run_is() { ( cd "$FX" && bash "$IS" "$@" 2>/dev/null ); }

TV="" TC="" LX="" LT="" LS=""
TI_MANIFEST="$REPO_ROOT/scripts/ci/tree-invariant-suites.txt"
lx_old() {
    local days="$1" e st; shift
    e=$(( $(date +%s) - days * 86400 ))
    st=$(date -d "@$e" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$e" +%Y%m%d%H%M.%S)
    touch -h -t "$st" "$@"
}

if _part a; then
change scripts/machine-setup/uninstall-plugins.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-uninstall\.sh$'; then pass "uninstall-plugins.sh -> scripts/test-uninstall.sh (one dir up)"; else fail "test-uninstall.sh not listed: $out"; fi
if grepq "$out" '^scripts/lanes/tests/plugins\.test\.mjs$'; then pass ".test.mjs suite listed"; else fail "mjs suite not listed: $out"; fi
if ! grepq "$out" 'test-other\.sh'; then pass "suite naming only uninstall.sh is not listed"; else fail "test-other.sh listed for an uninstall-plugins.sh change: $out"; fi
out="$(run_is "$range" --shell)"
if ! grepq "$out" '\.mjs$' && grepq "$out" '^scripts/test-uninstall\.sh$'; then pass "--shell keeps only test-*.sh"; else fail "--shell output wrong: $out"; fi

change scripts/machine-setup/install.sh
out="$(run_is "$range")"
if [ "$out" = "scripts/test-installer.sh" ]; then pass "install.sh change lists only its own suite (not uninstall.sh mentions)"; else fail "install.sh boundary: $out"; fi

change .claude/commands/pr-check.md
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-cmd\.sh$'; then pass "commands/pr-check.md -> suite naming /pr-check"; else fail "/pr-check suite not listed: $out"; fi
if ! grepq "$out" 'test-clean-cmd\.sh'; then pass "/pr-check_extra is not /pr-check"; else fail "boundary broke on /pr-check_extra: $out"; fi

change docs/foo/README.md
out="$(run_is "$range")"
if [ "$out" = "scripts/test-readme-foo.sh" ]; then pass "README.md matched via foo/README.md, bare README.md mention ignored"; else fail "generic basename: $out"; fi

change scripts/test-other.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-other\.sh$'; then pass "a changed suite is impacted by itself"; else fail "changed suite not listed: $out"; fi
if grepq "$out" '^scripts/test-wrapper\.sh$'; then pass "a suite that invokes the changed suite is impacted too"; else fail "caller of the changed suite not listed: $out"; fi

git -C "$FX" rm -q scripts/machine-setup/install.sh
git -C "$FX" commit -q -m "chore: drop install.sh"
range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
out="$(run_is "$range")"
if [ "$out" = "scripts/test-installer.sh" ]; then pass "deleted install.sh still lists test-installer.sh"; else fail "deleted file: $out"; fi

out="$( cd "$FX" && bash "$IS" 'nope..alsonope' 2>/dev/null )"; rc=$?
if [ "$rc" -eq 2 ] && [ -z "$out" ]; then pass "unresolvable range -> rc2, empty stdout"; else fail "bad range rc=$rc out=$out"; fi
( cd "$FX" && bash "$IS" 'HEAD' >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "range without .. -> rc2"; else fail "no-dots range rc=$rc"; fi

change scripts/machine-setup/uninstall-plugins.sh
( cd "$FX" && printf '' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "RED control: impacted suites with NO verdict -> row NOT clean (rc1)"; else fail "no-verdict fixture PR passed the row: rc=$rc"; fi
err="$( cd "$FX" && printf '' | bash "$IS" --check "$range" 2>&1 >/dev/null )"
if grepq "$err" 'scripts/test-uninstall\.sh'; then pass "the missing verdict names test-uninstall.sh"; else fail "missing suite not named: $err"; fi

V1='SUITE scripts/test-uninstall.sh = PASS'
V2='SUITE scripts/lanes/tests/plugins.test.mjs = SKIP no node on this host'
( cd "$FX" && printf '%s\n%s\n' "$V1" "$V2" | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then pass "PASS + SKIP-with-reason for every impacted suite -> clean (rc0)"; else fail "full verdict set refused: rc=$rc"; fi

( cd "$FX" && printf '%s\n%s\n' "$V1" 'SUITE scripts/lanes/tests/plugins.test.mjs = SKIP' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "SKIP without a reason is not a verdict (rc1)"; else fail "reasonless SKIP accepted: rc=$rc"; fi

err="$( cd "$FX" && printf '%s\n%s\n' "$V1" 'SUITE scripts/lanes/tests/plugins.test.mjs = BLOCKED denied: bun not permitted' | bash "$IS" --check "$range" 2>&1 >/dev/null )"; rc=$?
if [ "$rc" -eq 3 ] && grepq "$err" 'BLOCKED scripts/lanes/tests/plugins\.test\.mjs'; then pass "BLOCKED-with-denial is accounted for but NOT clean (rc3, names the suite)"; else fail "BLOCKED suite: rc=$rc err=$err"; fi

( cd "$FX" && printf '%s\n' 'SUITE scripts/lanes/tests/plugins.test.mjs = BLOCKED denied: bun not permitted' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "a missing verdict (rc1) still outranks BLOCKED (rc3)"; else fail "missing+blocked ordering: rc=$rc"; fi

( cd "$FX" && printf '%s\n%s\n' "$V1" 'SUITE scripts/lanes/tests/plugins.test.mjs = MAYBE' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "an unknown verdict word is not a verdict (rc1)"; else fail "unknown verdict accepted: rc=$rc"; fi

( cd "$FX" && printf '%s\n' 'SUITE scripts/test-uninstall.sh = PASS' 'SUITE scripts/test-elsewhere.sh = PASS' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "a verdict for a suite that is not impacted does not cover the one that is (rc1)"; else fail "stray verdict covered a missing suite: rc=$rc"; fi

REC_LEDGER="$(git -C "$FX" rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"
rec_head="${range##*..}"
git -C "$FX" update-ref refs/remotes/origin/main "${range%%..*}"
rm -rf "$REC_LEDGER"
plain_out="$( cd "$FX" && printf '%s\n%s\n' "$V1" "$V2" | bash "$IS" --check "$range" 2>&1 )"; plain_rc=$?
rec_out="$( cd "$FX" && printf '%s\n%s\n' "$V1" "$V2" | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" 2>&1 )"; rec_rc=$?
rows="$(grep -F '"kind":"impacted"' "$REC_LEDGER" 2>/dev/null)"
if [ "$rec_rc" -eq "$plain_rc" ] && [ "$rec_out" = "$plain_out" ]; then pass "T1.41 --record keeps --check's output and rc"; else fail "T1.41 --record changed the output or rc ($plain_rc to $rec_rc): $rec_out"; fi
if [ "$(printf '%s\n' "$rows" | grep -c .)" -eq 1 ] && grepq "$rows" -F '"impacted_n":2' && grepq "$rows" -F '"unverdicted_n":0' \
    && grepq "$rows" -F '"skip_n":1' && grepq "$rows" -F '"rc":0' && grepq "$rows" -F "\"head\":\"$rec_head\"" && grepq "$rows" -F '"branch":"feat/x"'; then
    pass "T1.41 one impacted row with its counts and skip_n"
else
    fail "T1.41 impacted row: $rows"
fi
rm -rf "$REC_LEDGER"
( cd "$FX" && printf '%s\n' "$V1" | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
rows="$(grep -F '"kind":"impacted"' "$REC_LEDGER" 2>/dev/null)"
if [ "$rc" -eq 1 ] && grepq "$rows" -F '"unverdicted_n":1' && grepq "$rows" -F '"rc":1'; then pass "T1.41 a missing verdict is recorded with rc 1"; else fail "T1.41 missing-verdict row: rc=$rc $rows"; fi
rm -rf "$REC_LEDGER"
( cd "$FX" && printf '' | bash "$IS" --check "$range" >/dev/null 2>&1 )
if [ ! -e "$REC_LEDGER" ]; then pass "T1.41 --check without --record writes no row"; else fail "T1.41 --check without --record wrote the ledger"; fi
mkdir -p "$REC_LEDGER"
( cd "$FX" && printf '%s\n%s\n' "$V1" "$V2" | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
rmdir "$REC_LEDGER"
if [ "$rc" -eq 4 ]; then pass "T1.41 a failed append exits 4"; else fail "T1.41 failed append rc=$rc (want 4)"; fi
( cd "$FX" && printf '' | bash "$IS" "$range" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "T1.41 --record without --check refuses (rc2)"; else fail "T1.41 --record without --check rc=$rc"; fi
( cd "$FX" && printf '' | bash "$IS" --check "$range" --record --branch feat/x >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "T1.41 --record without --head refuses (rc2)"; else fail "T1.41 --record without --head rc=$rc"; fi
rm -rf "$REC_LEDGER"
other_head="${range%%..*}"
( cd "$FX" && printf '%s\n%s\n' "$V1" "$V2" | bash "$IS" --check "$range" --record --branch feat/x --head "$other_head" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$REC_LEDGER" ]; then pass "T1.41 --record refuses a --head the range does not end at (rc2, no row)"; else fail "T1.41 head mismatch: rc=$rc"; fi
( cd "$FX" && printf '' | bash "$IS" --check "$rec_head..$rec_head" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$REC_LEDGER" ]; then pass "T1.41 --record refuses a range not from the default branch's merge-base (rc2, no row)"; else fail "T1.41 partial range: rc=$rc"; fi
rm -rf "$REC_LEDGER"
( cd "$FX" && printf '%s\n%s\n' "$V1" 'SUITE scripts/lanes/tests/plugins.test.mjs = SKIP ruled HIMMEL-x-roadmap-chief no bun on this host' | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
rows="$(grep -F '"kind":"impacted"' "$REC_LEDGER" 2>/dev/null)"
if [ "$rc" -eq 0 ] && grepq "$rows" -F '"local_pass":["scripts/test-uninstall.sh"]' && grepq "$rows" -F '"ruled_skip":["scripts/lanes/tests/plugins.test.mjs"]' && grepq "$rows" -F '"skip_n":1'; then
    pass "T5 the row lists local_pass and ruled_skip"
else
    fail "T5 local_pass / ruled_skip: rc=$rc $rows"
fi
for bare in 'SKIP ruled out by flake' 'SKIP ruled' 'SKIP ruled worker-1 flaky' 'SKIP ruled x-chief'; do
    rm -rf "$REC_LEDGER"
    ( cd "$FX" && printf '%s\n%s\n' "$V1" "SUITE scripts/lanes/tests/plugins.test.mjs = $bare" | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" >/dev/null 2>&1 ); rc=$?
    rows="$(grep -F '"kind":"impacted"' "$REC_LEDGER" 2>/dev/null)"
    if [ "$rc" -eq 0 ] && grepq "$rows" -F '"ruled_skip":[]' && grepq "$rows" -F '"skip_n":1'; then
        pass "T5d '$bare' is not a ruled SKIP"
    else
        fail "T5d '$bare': rc=$rc $rows"
    fi
done
rm -rf "$REC_LEDGER"
git -C "$FX" update-ref -d refs/remotes/origin/main

change docs/foo/other.md
out="$( cd "$FX" && printf '' | bash "$IS" --check "$range" 2>&1 )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '0 impacted'; then pass "no impacted suites -> rc0 '0 impacted'"; else fail "empty impacted set: rc=$rc out=$out"; fi

SHIM="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM"' EXIT
printf '#!/usr/bin/env bash\nfor a in "$@"; do if [ "$a" = grep ]; then echo "fatal: injected" >&2; exit 128; fi; done\nexec "%s" "$@"\n' "$(command -v git)" > "$SHIM/git"
chmod +x "$SHIM/git"
change scripts/machine-setup/uninstall-plugins.sh
out="$( cd "$FX" && PATH="$SHIM:$PATH" bash "$IS" "$range" 2>/dev/null )"; rc=$?
if [ "$rc" -eq 2 ] && [ -z "$out" ]; then pass "a failing git grep -> rc2, empty stdout (not an empty impacted set)"; else fail "git grep failure: rc=$rc out=$out"; fi
err="$( cd "$FX" && PATH="$SHIM:$PATH" bash "$IS" "$range" 2>&1 >/dev/null )"
if grepq "$err" 'git grep failed'; then pass "the failed search is named on stderr"; else fail "git grep failure not named: $err"; fi

change package.json
out="$(run_is "$range")"
if [ "$out" = "scripts/test-pkg.sh" ]; then pass "root-level package.json -> suite naming package.json"; else fail "root-level generic file reached nothing: $out"; fi

change scripts/hooks/block-foo-guard.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-stem-ext\.sh$'; then pass "changed hook -> suite naming it without .sh"; else fail "extensionless stem reference not listed: $out"; fi
if ! grepq "$out" 'test-stem-longer\.sh'; then pass "stem needle does not match a longer name (block-foo-guard-extra)"; else fail "stem matched a longer name: $out"; fi
if ! grepq "$out" 'test-stem-dotted\.sh'; then pass "stem needle does not match block-foo-guard.bak"; else fail "stem matched a dotted variant: $out"; fi
change scripts/lib/my_helper.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-stem-underscore\.sh$'; then pass "underscore stem named without .sh is listed"; else fail "underscore stem not listed: $out"; fi
change scripts/hooks/gate.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-stem-gate-full\.sh$' && ! grepq "$out" 'test-stem-word\.sh'; then pass "one-word stem (gate) is not matched extensionless"; else fail "one-word stem over-listed or control missing: $out"; fi
change scripts/hooks/block-foo-guard.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-stem-ext\.sh$' && ! grepq "$out" 'test-stem-lead\.sh'; then pass "stem needle has a leading boundary: x-block-foo-guard is another word"; else fail "stem matched x-block-foo-guard (no leading boundary) or control missing: $out"; fi
change scripts/hooks/a+b-c.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-stem-plus\.sh$'; then pass "stem with a regex metacharacter (a+b-c) matches its own literal"; else fail "escaped stem a+b-c did not select its own suite: $out"; fi
if ! grepq "$out" 'test-stem-plus-wild\.sh'; then pass "stem a+b-c is a literal, not the pattern a+b-c (aab-c unlisted)"; else fail "stem metacharacter acted as a pattern: $out"; fi
change scripts/lib/clo-lib.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-clo-stem\.sh$'; then pass "a changed lib -> its sourcing hook named by stem only in a suite"; else fail "closure sourcer's stem reference not listed: $out"; fi
change scripts/lib/caps-lib.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/handover/chief/test-chief-fx\.sh$'; then pass "a changed lib -> a suite naming only the script that sources it (the caps line shape)"; else fail "test-chief-fx.sh not listed for a caps-lib.sh change: $out"; fi

change scripts/eval/guard-corpus/diff
out="$(run_is "$range")"
if ! grepq "$out" 'test-diff-word\.sh'; then pass "extensionless diff: a bare common-word mention is not listed"; else fail "bare 'diff' suite over-listed: $out"; fi
if grepq "$out" '^scripts/test-guard-corpus\.sh$' && grepq "$out" '^scripts/test-diff-fullpath\.sh$'; then pass "extensionless diff: suites naming guard-corpus/diff or the full path stay listed"; else fail "path-naming suite under-listed: $out"; fi
change scripts/claude-fake
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-claude-fake\.sh$'; then pass "extensionless distinctive name: a quoted bare reference stays listed"; else fail "claude-fake suite under-listed: $out"; fi
change scripts/eval/guard-corpus/diff
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-diff-var\.sh$'; then pass "extensionless diff: a variable-built \$HERE/diff reference stays listed"; else fail "\$HERE/diff suite under-listed: $out"; fi

if grepq "$out" '^scripts/test-diff-source\.sh$'; then pass "bare 'source diff' after a cd is listed"; else fail "source diff suite under-listed: $out"; fi
if grepq "$out" '^scripts/test-diff-dot\.sh$'; then pass "bare '. \"diff\"' after a cd is listed"; else fail ". diff suite under-listed: $out"; fi
if grepq "$out" '^scripts/test-diff-directive\.sh$'; then pass "'# shellcheck source=diff' is listed"; else fail "shellcheck source=diff suite under-listed: $out"; fi
if grepq "$out" '^scripts/test-diff-dashdash\.sh$'; then pass "'source -- diff' is listed"; else fail "source -- diff suite under-listed: $out"; fi
if grepq "$out" '^scripts/test-diff-helper\.sh$'; then pass "a suite reaching diff through a sourcing helper is listed"; else fail "source-closure bare-name suite under-listed: $out"; fi
if ! grepq "$out" 'test-diff-plain\.sh' && ! grepq "$out" 'test-diff-prose\.sh' && ! grepq "$out" 'test-diff-word\.sh'; then pass "a plain 'diff a b' command and comment prose stay unlisted"; else fail "plain diff over-listed: $out"; fi

change 'scripts/q/we"ird.sh'
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-q-dquote\.sh$'; then pass "changed path with a double quote selects its suite"; else fail "double-quote path selected nothing: $out"; fi
change 'scripts/q/back\slash.sh'
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-q-backslash\.sh$'; then pass "changed path with a backslash selects its suite"; else fail "backslash path selected nothing: $out"; fi
change $'scripts/q/ta\tb.sh'
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-q-tab\.sh$'; then pass "changed path with a tab selects its suite"; else fail "tab path selected nothing: $out"; fi

mkf scripts/bin/bus
mkf scripts/test-bus-path.sh 'bash "$ROOT/scripts/bin/bus"'
mkf scripts/test-bus-var.sh 'BUS="$HERE/bus"'
mkf scripts/kit/wire-bus.sh 'bus="$kit/../bin/bus"; . "$lib"'
mkf scripts/test-wire-bus-only.sh 'bash scripts/kit/wire-bus.sh'
mkf scripts/kit/own-bus.sh $'bus="$kit/../bin/bus"\n. "$bus"'
mkf scripts/test-own-bus-only.sh 'bash scripts/kit/own-bus.sh'
mkf scripts/kit/cmt-asg-bus.sh 'lib=./other; . "$lib" # scripts/bin/bus'
mkf scripts/test-cmt-asg-bus-only.sh 'bash scripts/kit/cmt-asg-bus.sh'
mkf scripts/kit/cmt-src-bus.sh $'bus="$kit/../bin/bus"\necho ready # source "$bus"'
mkf scripts/test-cmt-src-bus-only.sh 'bash scripts/kit/cmt-src-bus.sh'
mkf scripts/kit/suffix-bus.sh $'bus="$kit/../bin/bus"\n. "$bus.sh"'
mkf scripts/test-suffix-bus-only.sh 'bash scripts/kit/suffix-bus.sh'
mkf scripts/kit/quoted-hash-bus.sh $'bus="$kit/../bin/bus"\nprintf \'%s\' \' \x23 note\'; . "$bus"'
mkf scripts/test-quoted-hash-bus-only.sh 'bash scripts/kit/quoted-hash-bus.sh'
mkf scripts/kit/brace-bus.sh $'bus="$kit/../bin/bus"\n. "${bus}.sh"'
mkf scripts/test-brace-bus-only.sh 'bash scripts/kit/brace-bus.sh'
mkf scripts/kit/semi-hash-bus.sh $'lib=./other;# scripts/bin/bus\n. "$lib"'
mkf scripts/test-semi-hash-bus-only.sh 'bash scripts/kit/semi-hash-bus.sh'
mkf scripts/kit/guard-bus.sh $'bus="$kit/../bin/bus"\n. "${bus:?bus path required}"'
mkf scripts/test-guard-bus-only.sh 'bash scripts/kit/guard-bus.sh'
mkf scripts/kit/alt-bus.sh $'bus="$kit/../bin/bus"\n. "${bus:+./other}"'
mkf scripts/test-alt-bus-only.sh 'bash scripts/kit/alt-bus.sh'
mkf scripts/kit/plainguard-bus.sh $'bus="$kit/../bin/bus"\n. "${bus?bus path required}"'
mkf scripts/test-plainguard-bus-only.sh 'bash scripts/kit/plainguard-bus.sh'
mkf scripts/kit/src-bus.sh 'source "$d/bin/bus"'
mkf scripts/test-src-bus-only.sh 'bash scripts/kit/src-bus.sh'
mkf scripts/bin/pipeline
mkf scripts/kit/wire-pipeline.sh 'p="$kit/../bin/pipeline"; . "$lib"'
mkf scripts/test-wire-pipeline-only.sh 'bash scripts/kit/wire-pipeline.sh'
mkf scripts/hub/bus-client.ts "import { x } from './bus';"
mkf scripts/hub/uses-bus-client.test.ts "import { c } from './bus-client';"
mkf scripts/hub/pipeline-client.ts "import { y } from './pipeline';"
mkf scripts/hub/uses-pipeline-client.test.ts "import { c } from './pipeline-client';"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add the short-name fixtures"
change scripts/bin/bus
out="$(run_is "$range")"
if ! grepq "$out" 'test-wire-bus-only\.sh'; then pass "short name: a suite reaching bus only through a script that assigns its path is not listed"; else fail "short-name assignment closure over-listed: $out"; fi
if grepq "$out" '^scripts/test-bus-path\.sh$' && grepq "$out" '^scripts/test-bus-var\.sh$'; then pass "short name: a suite naming the path or \$HERE/bus stays listed"; else fail "short-name direct match under-listed: $out"; fi
if ! grepq "$out" 'test-cmt-asg-bus-only\.sh'; then pass "short name: a path named only in a trailing comment is not an assignment"; else fail "short-name trailing-comment assignment over-listed: $out"; fi
if ! grepq "$out" 'test-cmt-src-bus-only\.sh'; then pass "short name: a source named only in a trailing comment does not source the variable"; else fail "short-name trailing-comment source over-listed: $out"; fi
if ! grepq "$out" 'test-suffix-bus-only\.sh'; then pass "short name: sourcing the variable with a suffix appended is not sourcing the path"; else fail "short-name suffixed source over-listed: $out"; fi
if grepq "$out" '^scripts/test-quoted-hash-bus-only\.sh$'; then pass "short name: a hash inside quotes does not hide a real source of the variable"; else fail "short-name quoted-hash source under-listed: $out"; fi
if ! grepq "$out" 'test-brace-bus-only\.sh'; then pass "short name: sourcing \${bus}.sh is not sourcing the path"; else fail "short-name braced suffix over-listed: $out"; fi
if ! grepq "$out" 'test-semi-hash-bus-only\.sh'; then pass "short name: a comment started right after a semicolon is not an assignment"; else fail "short-name semicolon comment over-listed: $out"; fi
if grepq "$out" '^scripts/test-guard-bus-only\.sh$'; then pass "short name: sourcing \${bus:?...} still counts as sourcing the variable"; else fail "short-name guarded operand under-listed: $out"; fi
if ! grepq "$out" 'test-alt-bus-only\.sh'; then pass "short name: \${bus:+alt} sources the alternative, not the path"; else fail "short-name alternate-value operand over-listed: $out"; fi
if grepq "$out" '^scripts/test-plainguard-bus-only\.sh$'; then pass "short name: sourcing \${bus?...} still counts as sourcing the variable"; else fail "short-name non-colon guard under-listed: $out"; fi
if grepq "$out" '^scripts/test-own-bus-only\.sh$'; then pass "short name: a suite reaching bus through a script that assigns it and sources that variable stays listed"; else fail "short-name sourced variable under-listed: $out"; fi
if grepq "$out" '^scripts/test-src-bus-only\.sh$'; then pass "short name: a suite reaching bus through an explicit source stays listed"; else fail "short-name source edge under-listed: $out"; fi
if ! grepq "$out" 'uses-bus-client\.test\.ts'; then pass "short name: a suite importing a module that imports some other module named bus is not listed"; else fail "short-name import key over-listed: $out"; fi
change scripts/bin/pipeline
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-wire-pipeline-only\.sh$'; then pass "a 6+ character extensionless name keeps the assignment closure"; else fail "long-name assignment closure under-listed: $out"; fi
if grepq "$out" '^scripts/hub/uses-pipeline-client\.test\.ts$'; then pass "a 6+ character extensionless name keeps the import key"; else fail "long-name import key under-listed: $out"; fi

mkf scripts/plug/.claude-plugin/plugin.json '{}'
mkf scripts/test-plugin-bare.sh 'grep -q plugin.json x'
mkf scripts/test-plugin-parent.sh 'grep -q ".claude-plugin/plugin.json" x'
mkf scripts/test-plugin-fullpath.sh 'grep -q scripts/plug/.claude-plugin/plugin.json x'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add the plugin.json fixtures"
change scripts/plug/.claude-plugin/plugin.json
out="$(run_is "$range")"
if ! grepq "$out" 'test-plugin-bare\.sh'; then pass "plugin.json: a bare mention is not listed"; else fail "bare plugin.json suite over-listed: $out"; fi
if grepq "$out" '^scripts/test-plugin-parent\.sh$' && grepq "$out" '^scripts/test-plugin-fullpath\.sh$'; then pass "plugin.json: a suite naming .claude-plugin/plugin.json or the full path stays listed"; else fail "path-naming plugin.json suite under-listed: $out"; fi

change scripts/machine-setup/uninstall-plugins.sh
out="$( cd "$FX/scripts/machine-setup" && bash "$IS" "$range" 2>/dev/null )"
if grepq "$out" '^scripts/test-uninstall\.sh$'; then pass "run from a subdirectory: repo-relative list still reaches test-uninstall.sh"; else fail "subdirectory run dropped suites: $out"; fi

mkf scripts/uniq-widget.sh
mkf 'scripts/test-café.sh' 'bash "$d/uniq-widget.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add widget + café suite"
change scripts/uniq-widget.sh
out="$(run_is "$range" --shell)"
if [ "$out" = "scripts/test-café.sh" ]; then pass "non-ASCII suite path is emitted verbatim"; else fail "non-ASCII suite path mangled: $out"; fi

mkf scripts/uniq-quoter.sh
mkf 'scripts/test-qg"x.sh' 'bash "$d/uniq-quoter.sh"'
mkf 'scripts/test-qg\y.sh' 'bash "$d/uniq-quoter.sh"'
mkf $'scripts/test-qg\tz.sh' 'bash "$d/uniq-quoter.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add quoter + quoted suites"
change scripts/uniq-quoter.sh
out="$(run_is "$range" --shell)"
want=$'scripts/test-qg\tz.sh\nscripts/test-qg"x.sh\nscripts/test-qg\\y.sh'
if [ "$(printf '%s\n' "$out" | LC_ALL=C sort)" = "$(printf '%s\n' "$want" | LC_ALL=C sort)" ]; then pass "suite paths with a double quote, backslash and tab are emitted verbatim"; else fail "quoted suite paths mangled: $out"; fi

SHIM2="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2"' EXIT
printf '#!/usr/bin/env bash\necho "sort: injected" >&2\nexit 2\n' > "$SHIM2/sort"
chmod +x "$SHIM2/sort"
out="$( cd "$FX" && PATH="$SHIM2:$PATH" bash "$IS" "$range" --shell 2>/dev/null )"; rc=$?
if [ "$rc" -eq 2 ] && [ -z "$out" ]; then pass "a failing sort -> rc2, empty stdout (not an empty impacted set)"; else fail "sort failure: rc=$rc out=$out"; fi
err="$( cd "$FX" && PATH="$SHIM2:$PATH" bash "$IS" "$range" --shell 2>&1 >/dev/null )"
if grepq "$err" 'sorting the impacted list failed'; then pass "the failed step is named on stderr"; else fail "sort failure not named: $err"; fi

mkf scripts/uniq-gadget.sh
mkf 'scripts/test-with space.sh' 'bash "$d/uniq-gadget.sh"'
mkf 'scripts/test-a=b.sh' 'bash "$d/uniq-gadget.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add gadget + spaced suites"
change scripts/uniq-gadget.sh
out="$(run_is "$range" --shell)"
if [ "$out" = "$(printf 'scripts/test-a=b.sh\nscripts/test-with space.sh')" ]; then pass "spaced suite paths are listed verbatim"; else fail "spaced suite paths not listed: $out"; fi
SP1='SUITE scripts/test-with space.sh = PASS'
SP2='SUITE scripts/test-a=b.sh = SKIP no gadget = here'
( cd "$FX" && printf '%s\n%s\n' "$SP1" "$SP2" | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then pass "verdicts for spaced/'='-bearing suite paths -> clean (rc0)"; else fail "spaced-path verdicts refused: rc=$rc"; fi
( cd "$FX" && printf '%s\n' "$SP2" | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "a spaced suite without its own verdict stays missing (rc1)"; else fail "missing spaced verdict passed: rc=$rc"; fi
( cd "$FX" && printf '%s\n%s\n' "$SP1" 'SUITE scripts/test-a=b.sh = SKIP' | bash "$IS" --check "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 1 ]; then pass "a reasonless SKIP on a spaced-path row is still no verdict (rc1)"; else fail "reasonless SKIP accepted on spaced path: rc=$rc"; fi

mkdir -p "$FX/.github/workflows"
run_rc() { ( cd "$FX" && bash "$IS" --runner-check 2>&1 ); }

apart_of() {
    python3 -I - "$REPO_ROOT" "$1" <<'PY'
import pathlib, re, shlex, sys
root = pathlib.Path(sys.argv[1])
ci = pathlib.Path(sys.argv[2]).read_text()
job = ci[ci.index("\n  other-js-suites:\n"):ci.index("\n  guardrail-matrices:\n")]
ran, globs = set(), 0
for step in re.split(r"\n      - ", job):
    run = re.search(r"run: .*live-witness\.sh\" run --label \S+ -- (.*)", step)
    if not run:
        continue
    cwd = re.search(r"working-directory: (\S+)", step)
    base = root / cwd.group(1) if cwd else root
    for glob in [a for a in shlex.split(run.group(1)) if not a.startswith("-") and re.search(r"\.test\.[cm]?[jt]s$", a)]:
        globs += 1
        ran.update(p.relative_to(root).as_posix() for p in base.glob(glob.removeprefix("./")) if not p.name.startswith("."))
body = (root / "scripts/cr/impacted-suites.sh").read_text()
body = body[body.index("runner_for() {"):body.index("runner_known_markers() {")]
arms = body[body.index("        scripts/api-lane/*.test.mjs"):body.rindex("        *)\n")]
mapped = set()
for line in arms.split("\n"):
    if re.match(r"^        \S+\)$", line):
        for pat in line.strip()[:-1].split("|"):
            mapped.update(p.relative_to(root).as_posix() for p in root.glob(pat))
if not globs or ran != mapped:
    print("job only: %s; runner_for only: %s" % (sorted(ran - mapped), sorted(mapped - ran)))
PY
}
apart="$(apart_of "$REPO_ROOT/.github/workflows/ci.yml")" || apart="the comparison did not run"
if [ -z "$apart" ]; then pass "the other-js-suites globs and their runner_for arms name the same files"; else fail "other-js-suites and runner_for disagree: $apart"; fi
sed 's| scripts/qa/\*\.test\.mjs scripts/state/tests/\*\.test\.mjs$| scripts/state/tests/*.test.mjs|' "$REPO_ROOT/.github/workflows/ci.yml" > "$FX/ci-dropped.yml"
out="$(apart_of "$FX/ci-dropped.yml")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'scripts/qa/'; then pass "a glob dropped from the test command but left in its ls is reported"; else fail "dropped test glob not reported: rc=$rc out=$out"; fi
rm -f "$FX/ci-dropped.yml"
nested=""
for f in scripts/api-lane/sub/x.test.mjs scripts/cr/tests/x.test.mjs scripts/install/sub/x.test.mjs scripts/qa/sub/x.test.mjs scripts/state/tests/sub/x.test.mjs scripts/handover/chief-kit/sub/x.test.ts marketplace/plugins/claude-hud/tests/sub/x.test.js marketplace/plugins/pstack/skills/statechart/scripts/test/sub/x.test.ts; do
    bash "$IS" --runner "$f" >/dev/null 2>&1; rc=$?
    [ "$rc" -eq 2 ] || nested="$nested $f:rc=$rc"
done
if [ -z "$nested" ]; then pass "--runner refuses a test below a sub-folder of a flat glob"; else fail "--runner maps tests no job runs:$nested"; fi
out="$(bash "$IS" --runner scripts/handover/chief-kit/x.test.ts 2>&1)"
if [ "$out" = 'bun test ./scripts/handover/chief-kit/x.test.ts --dots' ]; then pass "--runner gives bun an exact file path"; else fail "--runner bun path: $out"; fi

cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  new-suite:
    runs-on: ubuntu-latest
    steps:
      - run: npx vitest run scripts/newthing/foo.test.ts
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'newthing'; then pass "unmapped direct vitest step fails --runner-check, naming it"; else fail "unmapped vitest step: rc=$rc out=$out"; fi

cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  lanes-and-trust-suites:
    runs-on: ubuntu-latest
    steps:
      - run: bun test "scripts/lanes/tests/**/*.test.mjs"
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'lanes'; then pass "runner drift (node --test -> bun test) fails --runner-check, naming the suite"; else fail "runner drift: rc=$rc out=$out"; fi

cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  wrapped:
    steps:
      - run: bash scripts/ci/run-bun-tests.sh scripts/newthing scripts/newthing/foo.test.ts
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'newthing'; then pass "unmapped wrapped Bun step fails runner-check"; else fail "unmapped wrapped Bun step: rc=$rc out=$out"; fi
cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  wrapped:
    steps:
      - run: bash scripts/ci/run-bun-tests.sh scripts/lanes "scripts/lanes/tests/**/*.test.mjs"
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'runner drift'; then pass "wrapped Bun cannot evade node runner drift guard"; else fail "wrapped Bun drift: rc=$rc out=$out"; fi
cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  wrapped:
    steps:
      - run: bash scripts/ci/run-bun-tests.sh scripts/telegram scripts/telegram --dots
      - run: bun test scripts/telegram --dots
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "known wrapped and inline Bun invocations both pass"; else fail "known Bun invocation: rc=$rc out=$out"; fi
cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  wrapped:
    steps:
      - run: node --test "scripts/lanes/tests/**/*.test.mjs" && bash scripts/ci/run-bun-tests.sh scripts/telegram scripts/telegram --dots
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'ambiguous'; then pass "wrapped Bun plus node fails closed as ambiguous"; else fail "wrapped Bun ambiguity: rc=$rc out=$out"; fi

cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  weird:
    runs-on: ubuntu-latest
    steps:
      - run: node --test "scripts/lanes/tests/**/*.test.mjs" && bun test "scripts/lanes/tests/**/*.test.mjs"
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'ambiguous'; then pass "a line naming two runner families fails closed as ambiguous"; else fail "ambiguous line: rc=$rc out=$out"; fi

CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
bun_guard="$(sed -nE 's/^[ -]*run:(.*) && bash scripts\/ci\/run-bun-tests\.sh scripts\/observability .*/\1/p' "$CI_YML")"
node_guard="$(sed -n 's/^[ -]*run:\(.*\) && \(bash "\$GITHUB_WORKSPACE\/scripts\/ci\/live-witness\.sh" run --label [^ ]* -- \)\{0,1\}node --test .*scripts\/observability\/\*\.test\.mjs.*/\1/p' "$CI_YML")"
if [ -n "$bun_guard" ]; then pass "bun step's presence guard extracted from real ci.yml"; else fail "bun step guard not found in ci.yml"; fi
if [ -n "$node_guard" ]; then pass "node step globs scripts/observability/*.test.mjs in real ci.yml"; else fail "node step does not glob scripts/observability/*.test.mjs"; fi
GT="$FX/guard-tree"
guard_rc() { ( cd "$GT" && bash -c "$1" >/dev/null 2>&1 ); }
rm -rf "$GT"; mkdir -p "$GT/scripts/observability"
: > "$GT/scripts/observability/.gitkeep"
guard_rc "$bun_guard"; rc=$?
if [ "$rc" -ne 0 ]; then pass "bun guard fails when observability has no test files"; else fail "bun guard passed with an empty observability dir"; fi
: > "$GT/scripts/observability/a.test.ts"
guard_rc "$bun_guard"; rc=$?
if [ "$rc" -eq 0 ]; then pass "bun guard passes when observability has tests"; else fail "bun guard failed with observability populated: rc=$rc"; fi
rm -f "$GT"/scripts/observability/*.test.*
: > "$GT/scripts/op-env-parity.test.mjs"
guard_rc "$node_guard"; rc=$?
if [ "$rc" -ne 0 ]; then pass "node guard fails when no observability .test.mjs exists"; else fail "node guard passed with no observability .test.mjs"; fi
: > "$GT/scripts/observability/new-thing.test.mjs"
mkdir -p "$GT/scripts/observability/tests"; : > "$GT/scripts/observability/tests/nested.test.mjs"
guard_rc "$node_guard"; rc=$?
if [ "$rc" -eq 0 ]; then pass "node guard passes with a new observability .test.mjs"; else fail "node guard failed with a new .test.mjs: rc=$rc"; fi
cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  obs:
    runs-on: ubuntu-latest
    steps:
      - run: ls scripts/observability/*.test.mjs && node --test "scripts/observability/*.test.mjs"
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "observability node glob step is a known --runner-check marker"; else fail "glob step unmapped: rc=$rc out=$out"; fi
out="$(bash "$IS" --runner scripts/observability/new-thing.test.mjs 2>&1)"
if grepq "$out" 'node --test'; then pass "--runner maps a new observability .test.mjs to node --test"; else fail "--runner observability mjs: $out"; fi
out="$(bash "$IS" --runner marketplace/plugins/luna-mcp/tests/egress.test.ts 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = 'cd marketplace/plugins/luna-mcp && npm run build && node --test dist/tests/egress.test.js' ]; then pass "J16 --runner maps a luna-mcp suite to its compiled dist test"; else fail "J16 --runner luna-mcp: rc=$rc out=$out"; fi
cat > "$FX/.github/workflows/ci.yml" <<'YAML'
name: ci
on: push
jobs:
  node-suites:
    runs-on: ubuntu-latest
    steps:
      - run: bash "$GITHUB_WORKSPACE/scripts/ci/live-witness.sh" run --label node-suites/luna-mcp -- node --test --test-reporter="$GITHUB_WORKSPACE/scripts/ci/node-suite-reporter.mjs" --test-reporter-destination="$RUNNER_TEMP/js-suite-report/node-luna-mcp.jsonl" --test-reporter=spec --test-reporter-destination=stdout 'dist/tests/*.test.js'
YAML
out="$(run_rc)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "J17 the luna-mcp node --test step is a known --runner-check marker"; else fail "J17 luna-mcp step unmapped: rc=$rc out=$out"; fi

out="$(bash "$IS" --runner scripts/handover/chief-kit/readiness-tools.test.mjs 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = 'bash scripts/handover/chief-kit/readiness-adapter-suite.sh' ]; then pass "J18 --runner maps readiness-tools.test.mjs to its adapter suite (RED at base: no CI-runner mapping)"; else fail "J18 --runner readiness-tools: rc=$rc out=$out"; fi
readiness_manifest_wired() {
    grep -q -- '--test-reporter=.*node-suite-reporter.mjs.* --test-reporter-destination="\$report_dest"' "$1" &&
        grep -q -- 'js-suite-manifest.mjs.*node-readiness-adapter.jsonl' "$2" &&
        grep -q -- 'readiness-adapter-suite.sh --test-reporter-destination=.*node-readiness-adapter.jsonl' "$2" &&
        awk '/readiness-adapter-suite.sh --test-reporter-destination=/ { t = NR } /js-suite-manifest.mjs.*node-readiness-adapter.jsonl/ { m = NR } END { exit !(t && m && t < m) }' "$2"
}
RS="$REPO_ROOT/scripts/handover/chief-kit/readiness-adapter-suite.sh"
if readiness_manifest_wired "$RS" "$REPO_ROOT/.github/workflows/ci.yml"; then pass "J19 the adapter suite writes a node report and the node-suites (jira) manifest step reads it"; else fail "J19 readiness manifest wiring missing"; fi
RN="$(fixture_mktemp_dir)" || exit 1
sed 's/ --test-reporter-destination="\$report_dest"//' "$RS" > "$RN/suite.sh"
if [ -s "$RN/suite.sh" ] && ! readiness_manifest_wired "$RN/suite.sh" "$REPO_ROOT/.github/workflows/ci.yml"; then pass "J20 negative control: dropping the reporter destination turns the wiring check red"; else fail "J20 control did not turn red"; fi
printf '%s\n' 'run: node scripts/ci/js-suite-manifest.mjs --report node "$RUNNER_TEMP/js-suite-report/node-readiness-adapter.jsonl" .' 'run: bash scripts/handover/chief-kit/readiness-adapter-suite.sh --test-reporter-destination="$RUNNER_TEMP/js-suite-report/node-readiness-adapter.jsonl"' > "$RN/ci-late.yml"
if [ -s "$RN/ci-late.yml" ] && ! readiness_manifest_wired "$RS" "$RN/ci-late.yml"; then pass "J21 negative control: the adapter step after the manifest writer turns the wiring check red"; else fail "J21 control did not turn red"; fi
rm -rf "$RN"

mkdir -p "$FX/pkg-npm"
NPD="$(fixture_mktemp_dir)" || exit 1
mkdir -p "$NPD/package"
printf '{ "name": "picocolors", "version": "1.1.1", "main": "index.js" }\n' > "$NPD/package/package.json"
printf 'module.exports = { red: (s) => s };\n' > "$NPD/package/index.js"
tar -czf "$FX/pkg-npm/picocolors.tgz" -C "$NPD" package || exit 1
rm -rf "$NPD"
cat > "$FX/pkg-npm/package.json" <<'JSON'
{
  "name": "fixture-npm",
  "version": "1.0.0",
  "dependencies": { "picocolors": "file:picocolors.tgz" }
}
JSON
cat > "$FX/pkg-npm/package-lock.json" <<'JSON'
{
  "name": "fixture-npm",
  "version": "1.0.0",
  "lockfileVersion": 3,
  "requires": true,
  "packages": {
    "": { "name": "fixture-npm", "version": "1.0.0", "dependencies": { "picocolors": "file:picocolors.tgz" } },
    "node_modules/picocolors": {
      "version": "1.1.1",
      "resolved": "file:picocolors.tgz"
    }
  }
}
JSON
cat > "$FX/pkg-npm/script.mjs" <<'JS'
import pc from 'picocolors';
console.log(pc.red('ok'));
JS
cat > "$FX/pkg-npm/test-uses-dep.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
node "$dir/script.mjs"
SH
chmod +x "$FX/pkg-npm/test-uses-dep.sh"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add npm fixture package"

if (cd "$FX" && bash pkg-npm/test-uses-dep.sh >/dev/null 2>&1); then
    fail "RED control: raw suite should fail without node_modules installed"
else
    pass "RED control: raw suite fails without node_modules (base bug reproduced)"
fi
if [ ! -d "$FX/pkg-npm/node_modules" ]; then pass "RED control: node_modules absent before --run"; else fail "node_modules unexpectedly present before --run"; fi

out="$( cd "$FX" && bash "$IS" --run pkg-npm/test-uses-dep.sh 2>&1 )"; rc=$?
out_plain="$(printf '%s' "$out" | sed $'s/\x1b\\[[0-9;]*m//g')"
if [ "$rc" -eq 0 ] && grepq "$out_plain" '^ok$'; then pass "--run installs missing npm deps then runs the suite (GREEN)"; else fail "--run npm install+run: rc=$rc out=$out"; fi
if [ -d "$FX/pkg-npm/node_modules/picocolors" ]; then pass "--run left node_modules installed from the lockfile"; else fail "--run did not install node_modules"; fi
if grepq "$out" 'installing deps for pkg-npm'; then pass "--run names the package dir it is installing"; else fail "--run install message missing: $out"; fi

out2="$( cd "$FX" && bash "$IS" --run pkg-npm/test-uses-dep.sh 2>&1 )"; rc2=$?
if [ "$rc2" -eq 0 ] && ! grepq "$out2" 'installing deps'; then pass "--run is idempotent: no reinstall once node_modules exists"; else fail "--run second run: rc=$rc2 out=$out2"; fi

mkdir -p "$FX/pkg-bun"
cp "$FX/pkg-npm/picocolors.tgz" "$FX/pkg-bun/picocolors.tgz"
cat > "$FX/pkg-bun/package.json" <<'JSON'
{
  "name": "fixture-bun",
  "version": "1.0.0",
  "dependencies": { "picocolors": "file:picocolors.tgz" }
}
JSON
cat > "$FX/pkg-bun/bun.lock" <<'LOCK'
{
  "lockfileVersion": 2,
  "configVersion": 1,
  "workspaces": {
    "": {
      "name": "fixture-bun",
      "dependencies": {
        "picocolors": "file:picocolors.tgz",
      },
    },
  },
  "packages": {
    "picocolors": ["picocolors@picocolors.tgz", {}],
  }
}
LOCK
cat > "$FX/pkg-bun/script.mjs" <<'JS'
import pc from 'picocolors';
console.log(pc.red('ok-bun'));
JS
cat > "$FX/pkg-bun/test-uses-dep.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
bun "$dir/script.mjs"
SH
chmod +x "$FX/pkg-bun/test-uses-dep.sh"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add bun fixture package"

out="$( cd "$FX" && BUN_INSTALL_CACHE_DIR="$FX/.git/bun-cache" bash "$IS" --run pkg-bun/test-uses-dep.sh 2>&1 )"; rc=$?
out_plain="$(printf '%s' "$out" | sed $'s/\x1b\\[[0-9;]*m//g')"
if [ "$rc" -eq 0 ] && grepq "$out_plain" '^ok-bun$'; then pass "--run installs a bun.lock package via bun then runs the suite"; else fail "--run bun install+run: rc=$rc out=$out"; fi
if [ -d "$FX/pkg-bun/node_modules/picocolors" ]; then pass "--run left node_modules installed from bun.lock"; else fail "--run did not install bun node_modules"; fi
if grepq "$out" 'bun install --frozen-lockfile --ignore-scripts'; then pass "--run picks the frozen, script-ignoring bun install command"; else fail "--run bun install command not named: $out"; fi

mkdir -p "$FX/pkg-nolock"
cat > "$FX/pkg-nolock/package.json" <<'JSON'
{ "name": "fixture-nolock", "version": "1.0.0", "dependencies": { "left-pad": "1.0.0" } }
JSON
cat > "$FX/pkg-nolock/test-nolock.sh" <<'SH'
#!/usr/bin/env bash
echo should-not-run
SH
chmod +x "$FX/pkg-nolock/test-nolock.sh"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add nolock fixture package"
out="$( cd "$FX" && bash "$IS" --run pkg-nolock/test-nolock.sh 2>&1 )"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'no lockfile' && grepq "$out" 'pkg-nolock'; then pass "--run: missing lockfile is a hard FAIL naming the package dir (rc2), never a SKIP"; else fail "--run missing-lockfile: rc=$rc out=$out"; fi
if ! grepq "$out" 'should-not-run'; then pass "--run: the suite itself never ran after a failed install"; else fail "suite ran despite a missing lockfile: $out"; fi
err="$( cd "$FX" && bash "$IS" --run pkg-nolock/test-nolock.sh 2>&1 >/dev/null )"
if grepq "$err" '^impacted-suites: FAIL_INSTALL pkg-nolock/test-nolock\.sh '; then pass "--run: FAIL_INSTALL reaches stderr, where knockout-gate.sh reads it"; else fail "--run FAIL_INSTALL not on stderr: $err"; fi

rm -f "$FX/package.json"
mkf scripts/test-no-deps.sh 'echo unaffected'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: add no-deps suite, drop root package.json"
out="$( cd "$FX" && bash "$IS" --run scripts/test-no-deps.sh 2>&1 )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" 'unaffected'; then pass "--run: a suite with no package.json ancestor runs unchanged"; else fail "--run no-deps suite: rc=$rc out=$out"; fi

mkdir -p "$FX/scripts/jira/node_modules" "$FX/npx-stub"
printf '{ "name": "fixture-jira", "version": "1.0.0" }\n' > "$FX/scripts/jira/package.json"
printf 'x\n' > "$FX/scripts/jira/x.test.ts"
printf '#!/bin/sh\necho npx-was-called > "%s/npx-called"\n' "$FX" > "$FX/npx-stub/npx"
chmod +x "$FX/npx-stub/npx" || fail "cannot make the npx stub executable"
out="$( cd "$FX" && PATH="$FX/npx-stub:$PATH" bash "$IS" --run scripts/jira/x.test.ts 2>&1 )"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'scripts/jira/node_modules/.bin/vitest is missing' && grepq "$out" 'never falls back to npx'; then pass "--run: a missing local vitest binary is rc 2 naming the path"; else fail "--run missing vitest binary: rc=$rc out=$out"; fi
if [ ! -e "$FX/npx-called" ]; then pass "--run: a missing local vitest binary never falls back to npx"; else fail "--run called npx when the vitest binary was missing"; fi

js_end_rows() {
    local label="$1" path="$2" head="$3" inner="$4" body want got ok missing='did not report the end of its run'
    mkf "${path/js-end/inner}" "$head"$'\n''test("inner", () => {});'
    while IFS='|' read -r body want; do
        mkf "$path" "$head"$'\n'"${body/INNER/$inner}"
        ( cd "$FX" && env -u NODE_OPTIONS HIMMEL_OFFBOX_NODE_REPORTER=/not/installed.mjs bash "$IS" --run "$path" >"$FX/js-end.out" 2>&1 ); got=$?
        ok=0
        case "$want" in
            green) [ "$got" -eq 0 ] && ok=1 ;;
            early) [ "$got" -ne 0 ] && grep -q "$missing" "$FX/js-end.out" && ok=1 ;;
            red) [ "$got" -eq 1 ] && grep -q 'seen-failure' "$FX/js-end.out" && ! grep -q "$missing" "$FX/js-end.out" && ok=1 ;;
        esac
        if [ "$ok" = 1 ]; then pass "13966 --run $label: $want for: $body"; else fail "13966 --run $label: rc=$got, wanted $want for: $body: $(tail -n 5 "$FX/js-end.out")"; fi
    done <<'ROWS'
test("one", () => {}); test("two", () => { process.exit(0); }); test("three", () => {});|early
process.exit(0); test("one", () => {});|early
import { spawnSync } from "node:child_process"; test("one", () => { delete process.env.NODE_TEST_CONTEXT; process.exit(spawnSync(process.execPath, INNER, { stdio: "inherit" }).status); });|early
test("one", () => { throw Error("seen-failure"); });|red
test("one", () => {}); test.skip("two", () => {});|green
ROWS
}
js_end_rows node scripts/lessons/tests/js-end.test.mjs 'import { test } from "node:test";' '["--test", new URL("./inner.test.mjs", import.meta.url).pathname]'
js_end_rows bun scripts/config-ui/tests/js-end.test.ts 'import { test } from "bun:test";' '["test", new URL("./inner.test.ts", import.meta.url).pathname]'
mkf ended.mjs-other.mjs 'export default async function* (events) { for await (const event of events) yield `${event.type}\n`; }'
mkf scripts/lessons/tests/js-end.test.mjs 'import { test } from "node:test"; test("one", () => { process.exit(0); });'
( cd "$FX" && HIMMEL_OFFBOX_NODE_REPORTER="$FX/ended.mjs" NODE_OPTIONS="--test-reporter=$FX/ended.mjs-other.mjs --test-reporter-destination=stdout" bash "$IS" --run scripts/lessons/tests/js-end.test.mjs >"$FX/js-end.out" 2>&1 ); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'did not report the end of its run' "$FX/js-end.out"; then pass "13966 --run node: another reporter with a longer path does not stand in for the end record"; else fail "13966 --run node, longer reporter path: rc=$rc: $(tail -n 5 "$FX/js-end.out")"; fi
rm -rf "$FX/scripts/lessons" "$FX/scripts/config-ui" "$FX/js-end.out" "$FX/ended.mjs-other.mjs"
rm -rf "$FX/scripts/jira" "$FX/npx-stub" "$FX/npx-called"

change scripts/machine-setup/uninstall-plugins.sh
FF="$FX/from-file-21.txt"
printf 'SUITE scripts/test-uninstall.sh = PASS\nSUITE scripts/lanes/tests/plugins.test.mjs = SKIP no node on this host\n' > "$FF"
err="$( cd "$FX" && bash "$IS" --check "$range" --from-file "$FF" 2>&1 >/dev/null )"; rc=$?
if [ "$rc" -eq 0 ]; then pass "--check --from-file with the impacted suite's verdict -> clean (rc0)"; else fail "--from-file full verdict set refused: rc=$rc err=$err"; fi

( cd "$FX" && bash "$IS" "$range" --from-file "$FF" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "--from-file without --check refuses (rc2)"; else fail "--from-file sans --check: rc=$rc"; fi

err="$( cd "$FX" && bash "$IS" --check "$range" --from-file "$FX/nope-23.txt" 2>&1 >/dev/null )"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$err" 'does not exist'; then pass "--from-file missing path -> rc2, names the reason"; else fail "--from-file missing path: rc=$rc err=$err"; fi

printf 'SUITE scripts/test-uninstall.sh = PASS\n' > "$FX/real-24.txt"
ln -s "$FX/real-24.txt" "$FX/link-24.txt" 2>/dev/null
if [ -L "$FX/link-24.txt" ]; then
    err="$( cd "$FX" && bash "$IS" --check "$range" --from-file "$FX/link-24.txt" 2>&1 >/dev/null )"; rc=$?
    if [ "$rc" -eq 2 ] && grepq "$err" 'symlink'; then pass "--from-file symlinked path -> rc2, names the reason"; else fail "--from-file symlink: rc=$rc err=$err"; fi
else
    echo "SKIP 24: platform cannot create symlinks without elevated privilege"
fi

: > "$FX/empty-25.txt"
out="$( cd "$FX" && bash "$IS" --check "$range" --from-file "$FX/empty-25.txt" 2>&1 )"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'without a verdict'; then pass "--from-file empty path with a non-empty impacted set -> rc1, names the gap"; else fail "--from-file empty path against impacted suites: rc=$rc out=$out"; fi

mkdir -p "$FX/docs/bar"
if change docs/bar/other-26.md; then
    out="$( cd "$FX" && bash "$IS" --check "$range" --from-file "$FX/empty-25.txt" 2>&1 )"; rc=$?
    if [ "$rc" -eq 0 ] && grepq "$out" '0 impacted'; then pass "--from-file empty path with an empty impacted set -> rc0 '0 impacted'"; else fail "--from-file empty path against no impacted suites: rc=$rc out=$out"; fi
else
    fail "fixture setup failed for section 26 (docs/bar/other-26.md)"
fi

mkf scripts/lib/far.sh
mkf scripts/lib/deep.sh '. "$here/far.sh"'
mkf scripts/lib/mid.sh 'source "$here/deep.sh"'
mkf scripts/test-top.sh 'bash "$d/lib/mid.sh"'
mkf scripts/lib/noise.sh 'echo "see far.sh and deep.sh"'
mkf scripts/test-noise.sh 'bash "$d/lib/noise.sh"'
mkf scripts/lib/cyc-a.sh '. "$here/cyc-b.sh"'
mkf scripts/lib/cyc-b.sh '. "$here/cyc-a.sh"'
mkf scripts/test-cyc.sh 'bash "$d/lib/cyc-a.sh"'
gv_a=HIMMEL_UNINSTALL_
gv_b=REAL_HOME
mkf scripts/guard-setter.sh "${gv_a}${gv_b}=1 bash x"
mkf scripts/guard-plain.sh 'echo nothing'
mkf scripts/test-uninstall-real-home-callers.sh 'grep -r "$V" scripts'
mkf scripts/lib/sp-a.sh
mkf scripts/lib/sp-b.sh 'source sp-a.sh'
mkf scripts/lib/sp-c.sh '. sp-b.sh'
mkf scripts/test-sp.sh 'bash "$d/lib/sp-c.sh"'
mkf scripts/lib/vs-lib.sh
mkf scripts/vs-user.sh $'_VS_LIB="$d/lib/vs-lib.sh"\nfor _l in "$_VS_LIB"; do\n  . "$_l"\ndone'
mkf scripts/test-vs.sh 'bash "$d/vs-user.sh"'
mkf scripts/lib/dr-lib.sh
mkf scripts/dr-user.sh $'# shellcheck source=lib/dr-lib.sh\n. "$(pick_lib)"'
mkf scripts/test-dr.sh 'bash "$d/dr-user.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: closure fixtures"
change scripts/lib/far.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-top\.sh$'; then pass "far.sh (2 source hops behind mid.sh) -> test-top.sh"; else fail "closure miss: $out"; fi
if ! grepq "$out" 'test-noise\.sh'; then pass "a non-source mention of far.sh/deep.sh does not widen"; else fail "non-source line widened the closure: $out"; fi
change scripts/lib/cyc-b.sh
change scripts/lib/sp-a.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-sp\.sh$'; then pass "single-space 'source x' / '. x' forms are followed (2 hops)"; else fail "single-space source form missed: $out"; fi
change scripts/lib/vs-lib.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-vs\.sh$'; then pass "variable sourcing (_LIB=...; . \"\$_l\") is followed (backfill-sessions idiom)"; else fail "variable-sourcing miss: $out"; fi
change scripts/lib/dr-lib.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-dr\.sh$'; then pass "a '# shellcheck source=<path>' directive is followed"; else fail "shellcheck-directive miss: $out"; fi
change scripts/lib/cyc-b.sh
# gnu-ok: timeout is guarded by command -v and falls back to an unbounded run
if command -v timeout >/dev/null 2>&1; then out="$( cd "$FX" && timeout 20 bash "$IS" "$range" 2>/dev/null )"; rc=$?; else out="$(run_is "$range")"; rc=0; fi
if [ "$rc" -eq 0 ] && grepq "$out" '^scripts/test-cyc\.sh$'; then pass "source cycle terminates and still lists test-cyc.sh"; else fail "cycle rc=$rc out=$out"; fi

change scripts/guard-setter.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-uninstall-real-home-callers\.sh$'; then pass "fence-lifting setter -> callers scan listed"; else fail "3868 miss: $out"; fi
change scripts/guard-plain.sh
out="$(run_is "$range")"
if ! grepq "$out" 'real-home-callers'; then pass "a file without the variable does not pull the callers scan"; else fail "callers scan over-selected: $out"; fi

lg_dir=.himmel
mkf scripts/observability/test-ledgers-registry.sh 'git ls-files scripts'
mkf scripts/new-jsonl-writer.sh "echo x"
mkf scripts/new-log-writer.sh "echo x"
mkf scripts/no-ledger.sh 'echo nothing'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: ledger fixtures"
printf '%s\n' "out=\"\$HOME/${lg_dir}/failure-routes.jsonl\"" >> "$FX/scripts/new-jsonl-writer.sh"
change scripts/new-jsonl-writer.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/observability/test-ledgers-registry\.sh$'; then pass "added .jsonl ledger literal -> ledger registry lint listed"; else fail "4789 jsonl miss: $out"; fi
printf '%s\n' "log=~/${lg_dir}/sub/run.log" >> "$FX/scripts/new-log-writer.sh"
change scripts/new-log-writer.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/observability/test-ledgers-registry\.sh$'; then pass "added .log ledger literal -> ledger registry lint listed"; else fail "4789 log miss: $out"; fi
change scripts/no-ledger.sh
out="$(run_is "$range")"
if ! grepq "$out" 'test-ledgers-registry'; then pass "a file without a ledger literal does not pull the registry lint"; else fail "registry lint over-selected: $out"; fi

change scripts/lib/far.sh
printf 'scripts/test-other.sh\nscripts/test-top.sh\n' > "$FX/red-29.txt"
out="$( cd "$FX" && bash "$IS" --selector-miss "$range" --red-file "$FX/red-29.txt" 2>/dev/null )"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" '^selector-miss: scripts/test-other\.sh scripts/lib/far\.sh$' && ! grepq "$out" 'test-top'; then pass "selector-miss row for the skipped red suite only (rc1)"; else fail "selector-miss rc=$rc out=$out"; fi
printf 'scripts/test-top.sh\n' > "$FX/red-29b.txt"
out="$( cd "$FX" && bash "$IS" --selector-miss "$range" --red-file "$FX/red-29b.txt" 2>/dev/null )"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "every red suite was selected -> no rows (rc0)"; else fail "selector-miss clean case rc=$rc out=$out"; fi
( cd "$FX" && bash "$IS" --selector-miss "$range" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "--selector-miss without --red-file -> rc2"; else fail "selector-miss usage rc=$rc"; fi

mkf scripts/lib/cm-lib.sh
mkf scripts/lib/cm-prose.sh $'# Same source and spelling as cm-lib.sh\'s field\n  # source cm-lib.sh is the real one\necho prose'
mkf scripts/test-cm-prose.sh 'bash "$d/lib/cm-prose.sh"'
mkf scripts/lib/cm-asg.sh $'_CM="$d/cm-lib.sh"\n# the source $_CM line lives elsewhere\necho asg'
mkf scripts/test-cm-asg.sh 'bash "$d/lib/cm-asg.sh"'
mkf scripts/lib/cm-real.sh $'if x; then\n    source "$here/cm-lib.sh"   # trailing comment\nfi'
mkf scripts/test-cm-real.sh 'bash "$d/lib/cm-real.sh"'
mkf scripts/lib/cm-chain.sh 'true; . cm-lib.sh'
mkf scripts/test-cm-chain.sh 'bash "$d/lib/cm-chain.sh"'
mkf scripts/lib/cm-var.sh $'_CM="$d/cm-lib.sh"\n    . "$_CM"'
mkf scripts/test-cm-var.sh 'bash "$d/lib/cm-var.sh"'
mkf scripts/lib/cm-sub.sh $'(source cm-lib.sh)\n(. "$_CM")'
mkf scripts/test-cm-sub.sh 'bash "$d/lib/cm-sub.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: comment-prose closure fixtures"
change scripts/lib/cm-lib.sh
out="$(run_is "$range")"
if ! grepq "$out" 'test-cm-prose\.sh'; then pass "a comment that says 'source ... cm-lib.sh' does not widen"; else fail "comment prose widened the closure: $out"; fi
if ! grepq "$out" 'test-cm-asg\.sh'; then pass "a comment 'source \$var' does not make an assigning file a variable sourcer"; else fail "comment var-source widened the closure: $out"; fi
if grepq "$out" '^scripts/test-cm-real\.sh$'; then pass "an indented real source line with a trailing comment is still followed"; else fail "indented source missed: $out"; fi
if grepq "$out" '^scripts/test-cm-chain\.sh$'; then pass "a chained '; . x' source is still followed"; else fail "chained source missed: $out"; fi
if grepq "$out" '^scripts/test-cm-var\.sh$'; then pass "an indented variable-sourcing file is still followed"; else fail "indented var-source missed: $out"; fi
if grepq "$out" '^scripts/test-cm-sub\.sh$'; then pass "a subshell '(source x)' is still followed"; else fail "subshell source missed: $out"; fi

mkf scripts/lib/cmo-lib.sh
mkf scripts/test-cmo-hash.sh $'#!/usr/bin/env bash\n# drives cmo-lib.sh end to end\necho x'
mkf scripts/test-cmo-indent.sh $'if true; then\n    # see scripts/lib/cmo-lib.sh\n    :\nfi'
mkf scripts/test-cmo-stemcmt.sh $'# guard_rc cmo-lib "x"\necho x'
mkf scripts/test-cmo-after-hd.sh $'cat <<EOF > f\nx\nEOF\n# cmo-lib.sh\necho "it\'s"'
mkf scripts/test-cmo-after-str.sh $'s=\'\nline\n\'\n# cmo-lib.sh'
mkf scripts/lib/cmo.test.mjs $'// drives cmo-lib.sh\nconsole.log(1);'
mkf scripts/lib/cmo-indent.test.ts $'function f() {\n    // cmo-lib.sh\n}'
mkf scripts/test-cmo-exec.sh 'bash "$d/lib/cmo-lib.sh"'
mkf scripts/test-cmo-source.sh '. "$d/lib/cmo-lib.sh"'
mkf scripts/test-cmo-arg.sh 'run_gate --lib "$d/lib/cmo-lib.sh"'
mkf scripts/test-cmo-cmdpos.sh 'cmo-lib.sh --help'
mkf scripts/test-cmo-stem.sh 'guard_rc cmo-lib "x"'
mkf scripts/test-cmo-string.sh 'msg="see cmo-lib.sh"'
mkf scripts/test-cmo-sqmulti.sh $'s=\'\n# cmo-lib.sh\n\''
mkf scripts/test-cmo-dqmulti.sh $'s="a\n  # cmo-lib.sh\n"'
mkf scripts/test-cmo-heredoc.sh $'cat <<\'EOF\' > f\n# cmo-lib.sh\nEOF'
mkf scripts/test-cmo-heredoc-dash.sh $'\tcat <<-END > f\n\t# cmo-lib.sh\n\tEND'
mkf scripts/test-cmo-trail.sh 'true # cmo-lib.sh'
mkf scripts/test-cmo-expand.sh $'p=${q#*/} # x\n${#a} cmo-lib.sh'
mkf scripts/test-cmo-directive.sh $'# shellcheck source=scripts/lib/cmo-lib.sh\n. "$d/lib/$n"'
mkf scripts/test-cmo-names.sh $'# selector: names cmo-lib.sh other.sh\necho x'
mkf scripts/lib/cmo-exec.test.mjs "execFileSync('bash', ['cmo-lib.sh']);"
mkf scripts/lib/cmo-tpl.test.mjs $'const s = `\n// cmo-lib.sh\n`;'
mkf scripts/lib/cmo-trail.test.js 'run(); // cmo-lib.sh'
mkf scripts/lib/cmo-names.test.mjs $'// selector: names cmo-lib.sh\ntest();'
mkf scripts/lib/cmo-cont.test.mjs $'const s = \'a\\\n// cmo-lib.sh\';'
mkf scripts/lib/cmo-after-cont.test.mjs $'const s = \'a\\\nb\';\n// cmo-lib.sh'
mkf scripts/lib/cmo-nested.test.mjs $'const s = `${c ? `a` : `b`}\n// cmo-lib.sh\n`;'
mkf scripts/lib/cmo-return.test.mjs $'function f(x) { return /`/.test(x); }\n// cmo-lib.sh'
mkf scripts/test-cmo-shcont.sh $'x=a\\\n#cmo-lib.sh'
mkf scripts/test-cmo-shcont-quote.sh $'x=a\\\n#foo"\n# cmo-lib.sh\n"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: comment-only mention fixtures"
change scripts/lib/cmo-lib.sh
plan_out="$( cd "$FX" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$range" 2>&1 )"
out="$(awk '$1 == "LOCAL" { print $2 }' <<< "$plan_out")"
cmo_cmt="test-cmo-hash.sh test-cmo-indent.sh test-cmo-stemcmt.sh test-cmo-after-hd.sh test-cmo-after-str.sh lib/cmo.test.mjs lib/cmo-indent.test.ts lib/cmo-after-cont.test.mjs lib/cmo-return.test.mjs"
for s in $cmo_cmt; do
    if ! grepq "$out" -Fx "scripts/$s"; then pass "30b --plan: a whole-line comment mention does not list scripts/$s"; else fail "30b --plan listed comment-only scripts/$s: $out"; fi
done
for s in test-cmo-exec.sh test-cmo-source.sh test-cmo-arg.sh test-cmo-cmdpos.sh test-cmo-stem.sh test-cmo-string.sh test-cmo-sqmulti.sh test-cmo-dqmulti.sh test-cmo-heredoc.sh test-cmo-heredoc-dash.sh test-cmo-trail.sh test-cmo-expand.sh test-cmo-directive.sh test-cmo-names.sh lib/cmo-exec.test.mjs lib/cmo-tpl.test.mjs lib/cmo-trail.test.js lib/cmo-names.test.mjs lib/cmo-cont.test.mjs lib/cmo-nested.test.mjs test-cmo-shcont.sh test-cmo-shcont-quote.sh; do
    if grepq "$out" -Fx "scripts/$s"; then pass "30b --plan CONTROL scripts/$s is still listed"; else fail "30b --plan CONTROL scripts/$s dropped: $out"; fi
done
if grepq "$plan_out" -Fx 'impacted-suites: dropped-comment-only=9'; then pass "30b --plan prints the narrowing: dropped-comment-only=9"; else fail "30b --plan dropped-comment-only line missing or wrong: $plan_out"; fi
err="$( cd "$FX" && printf '' | bash "$IS" --check "$range" 2>&1 >/dev/null )"
if grepq "$err" -F 'scripts/test-cmo-exec.sh' && ! grepq "$err" -F 'scripts/test-cmo-hash.sh' && grepq "$err" -Fx 'impacted-suites: dropped-comment-only=9'; then pass "30b --check owes no verdict for a comment-only suite and owes one for a control"; else fail "30b --check verdict set: $err"; fi
out="$(run_is "$range")"
err="$( cd "$FX" && bash "$IS" "$range" 2>&1 >/dev/null )"
none_listed=1
for s in $cmo_cmt; do ! grepq "$out" -Fx "scripts/$s" || none_listed=0; done
if [ "$none_listed" -eq 1 ] && [ -z "$err" ]; then pass "30b the plain listing names no comment-only suite and prints nothing to stderr"; else fail "30b plain listing still lists a comment-only suite: err=$err out=$out"; fi
all_control=1
for s in test-cmo-exec.sh test-cmo-source.sh test-cmo-string.sh test-cmo-heredoc.sh test-cmo-trail.sh lib/cmo-exec.test.mjs lib/cmo-tpl.test.mjs lib/cmo-names.test.mjs; do grepq "$out" -Fx "scripts/$s" || all_control=0; done
if [ "$all_control" -eq 1 ]; then pass "30b the plain listing still names a suite that really reads the file (CONTROL)"; else fail "30b plain listing dropped a real reader: $out"; fi
out="$(run_is "$range" --shell)"
if grepq "$out" -Fx 'scripts/test-cmo-hash.sh' && grepq "$out" -Fx 'scripts/test-cmo-after-hd.sh' && ! grepq "$out" -F '.test.'; then pass "30b --shell (what CI selects from) still lists a comment-only suite --check drops"; else fail "30b --shell narrowed: $out"; fi
REC_LEDGER="$(git -C "$FX" rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"
rec_head="${range##*..}"
git -C "$FX" update-ref refs/remotes/origin/main "${range%%..*}"
rm -rf "$REC_LEDGER"
c_ruled='SUITE scripts/test-cmo-indent.sh = SKIP ruled HIMMEL-x-roadmap-chief no host for it'
c_in="$(printf '%s\n' 'SUITE scripts/test-cmo-hash.sh = PASS' "$c_ruled" 'SUITE scripts/test-cmo-exec.sh = PASS' 'SUITE scripts/test-nowhere.sh = PASS' 'SUITE scripts/test-nowhere-ruled.sh = SKIP ruled HIMMEL-x-roadmap-chief not impacted')"
c_plain="$( cd "$FX" && printf '%s\n' "$c_in" | bash "$IS" --check "$range" 2>&1 )"; c_plain_rc=$?
c_rec="$( cd "$FX" && printf '%s\n' "$c_in" | bash "$IS" --check "$range" --record --branch feat/x --head "$rec_head" 2>&1 )"; c_rec_rc=$?
rows="$(grep -F '"kind":"impacted"' "$REC_LEDGER" 2>/dev/null)"
c_n="$(sed -n 's/^impacted-suites: \([0-9][0-9]*\) impacted, .*/\1/p' <<< "$c_rec")"
if [ "$c_rec_rc" -eq "$c_plain_rc" ] && [ "$c_rec" = "$c_plain" ] && [ "$c_rec_rc" -eq 1 ]; then pass "9901 --record keeps --check's output and rc with comment-only verdicts present"; else fail "9901 --record changed the output or rc ($c_plain_rc to $c_rec_rc): $c_rec"; fi
if grepq "$rows" -F '"local_pass":["scripts/test-cmo-exec.sh","scripts/test-cmo-hash.sh"]'; then pass "9901 the row's local_pass holds the PASS given for a comment-only dropped suite"; else fail "9901 local_pass: $rows"; fi
if grepq "$rows" -F '"ruled_skip":["scripts/test-cmo-indent.sh"]'; then pass "9901 the row's ruled_skip holds the ruled SKIP given for a comment-only dropped suite"; else fail "9901 ruled_skip: $rows"; fi
if grepq "$rows" -F "\"impacted_n\":$c_n" && [ -n "$c_n" ] && grepq "$rows" -F '"skip_n":0' && grepq "$rows" -F '"rc":1'; then pass "9901 impacted_n and skip_n count only the impacted list (a dropped suite adds nothing)"; else fail "9901 counts (impacted $c_n): $rows"; fi
if ! grepq "$rows" -F 'test-nowhere'; then pass "9901 a verdict for a path in neither list does not reach the row"; else fail "9901 a stray verdict reached the row: $rows"; fi
if grepq "$c_rec" -F 'MISSING VERDICT scripts/test-cmo-source.sh' && ! grepq "$c_rec" -F 'MISSING VERDICT scripts/test-cmo-hash.sh' && grepq "$c_rec" -Fx 'impacted-suites: dropped-comment-only=9'; then pass "9901 an executing suite with no verdict is still MISSING; dropped-comment-only prints as before"; else fail "9901 check output: $c_rec"; fi
rm -rf "$REC_LEDGER"
git -C "$FX" update-ref -d refs/remotes/origin/main
printf 'x.none filter=none\n' > "$FX/.gitattributes"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: an attribute that rewrites content"
printf '# changed\n' >> "$FX/scripts/lib/cmo-lib.sh"
git -C "$FX" commit -q -am "fix: change cmo-lib.sh under the attribute"
arange="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
out="$( cd "$FX" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$arange" 2>/dev/null | awk '$1 == "LOCAL" { print $2 }' )"
if ! grepq "$out" -Fx 'scripts/test-cmo-hash.sh' && ! grepq "$out" -Fx 'scripts/lib/cmo.test.mjs' && grepq "$out" -Fx 'scripts/test-cmo-heredoc.sh' && grepq "$out" -Fx 'scripts/lib/cmo-tpl.test.mjs'; then pass "30b the per-file path (.gitattributes filter) drops the same comment-only suites"; else fail "30b per-file path proof list: $out"; fi
git -C "$FX" rm -q .gitattributes
git -C "$FX" commit -q -m "chore: drop the attribute"
mkf scripts/_nw-helper.sh
mkf scripts/wt-tool.sh 'bash "$d/_nw-helper.sh"'
mkf scripts/test-wt-exec.sh $'# wt-tool.sh runs _nw-helper.sh\nbash "$d/wt-tool.sh"'
mkf scripts/test-wt-exec-names.sh $'# selector: names _nw-helper.sh\nbash "$d/wt-tool.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: an exec edge the selector cannot follow"
change scripts/_nw-helper.sh
out="$( cd "$FX" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$range" 2>/dev/null | awk '$1 == "LOCAL" { print $2 }' )"
if grepq "$out" -Fx 'scripts/test-wt-exec-names.sh' && ! grepq "$out" -Fx 'scripts/test-wt-exec.sh'; then pass "30b an exec-edge suite stays on --plan through its selector: names line, and drops with a prose comment alone"; else fail "30b exec-edge proof list: $out"; fi
err="$( cd "$FX" && printf '' | bash "$IS" --check "$range" 2>&1 >/dev/null )"
if grepq "$err" -F 'scripts/test-wt-exec-names.sh' && ! grepq "$err" -F 'scripts/test-wt-exec.sh'; then pass "30b --check owes a verdict for the exec-edge suite that names its file on a selector: names line"; else fail "30b exec-edge --check: $err"; fi

mkdir -p "$FX/scripts/docs" "$FX/scripts/hooks/lib" "$FX/scripts/handover/chief-kit"
for s in scripts/docs/test-dev-graph.sh scripts/hooks/test-escape-class-corpus.sh scripts/docs/test-workflow-page-drift.sh scripts/docs/test-how-a-change-ships.sh; do
    cp "$REPO_ROOT/$s" "$FX/$s"
done
mkf scripts/handover/chief-kit/grant-round.sh
mkf scripts/hooks/lib/headless-spawn-join.sh
mkf docs/plan-charter.md
mkf scripts/handover/chief-kit/next-dispatchable.sh
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: real widening suites"
for pair in scripts/handover/chief-kit/grant-round.sh:scripts/docs/test-dev-graph.sh \
            scripts/hooks/lib/headless-spawn-join.sh:scripts/hooks/test-escape-class-corpus.sh \
            docs/plan-charter.md:scripts/docs/test-workflow-page-drift.sh \
            scripts/handover/chief-kit/next-dispatchable.sh:scripts/docs/test-how-a-change-ships.sh; do
    named="${pair%%:*}"; suite="${pair#*:}"
    change "$named"
    out="$( cd "$FX" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$range" 2>/dev/null | awk '$1 == "LOCAL" { print $2 }' )"
    if grepq "$out" -Fx "$suite"; then pass "30c an edit to ${named##*/} still puts $suite on the --plan list"; else fail "30c $suite not on the --plan list for ${named##*/}: $out"; fi
done
git -C "$FX" rm -q scripts/docs/test-dev-graph.sh scripts/hooks/test-escape-class-corpus.sh scripts/docs/test-workflow-page-drift.sh scripts/docs/test-how-a-change-ships.sh
git -C "$FX" commit -q -m "chore: drop the real widening suites"

mkf scripts/guardrails/test-lint-fail-open.sh 'bash "$d/lint-fail-open.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: scan-roots fixtures"
mkdir -p "$FX/scripts/lanes/lib" "$FX/docs/scan-31"
change scripts/lanes/lib/worker-cost-row.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/guardrails/test-lint-fail-open\.sh$'; then pass "a new file under scripts/lanes/ -> test-lint-fail-open.sh (scan root)"; else fail "scan-root miss on the PR-1734 shape: $out"; fi
change docs/scan-31/new.sh
out="$(run_is "$range")"
if ! grepq "$out" 'test-lint-fail-open'; then pass "a new file outside every scan root does not list the scanning suite"; else fail "scan root over-selected: $out"; fi

mkf scripts/hooks/test-wired-hooks-integrity-resolution.sh 'echo sweep'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: wired-hook sweep fixture"
mkdir -p "$FX/.claude" "$FX/.codex"
mkdir -p "$FX/scripts/guardrails" "$FX/scripts/handover"
for f in scripts/hooks/some-guard.sh scripts/lib/some-lib.sh scripts/guardrails/lib.sh scripts/handover/queue-lock.sh .claude/settings.json .codex/hooks.json .codex/hook-chains.conf; do
  change "$f"
  out="$(run_is "$range")"
  if grepq "$out" '^scripts/hooks/test-wired-hooks-integrity-resolution\.sh$'; then pass "$f -> test-wired-hooks-integrity-resolution.sh (scan root)"; else fail "wired-hook sweep not selected for $f: $out"; fi
done

mkf scripts/testing/test-unwired-hooks.sh 'echo unwired'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: unwired-hooks fixture"
mkdir -p "$FX/scripts/hooks" "$FX/marketplace/plugins/p/hooks" "$FX/docs/setup"
UWH='^scripts/testing/test-unwired-hooks\.sh$'
for f in scripts/hooks/brand-new-guard.sh scripts/hooks/new-guard.mjs .claude/settings.json .codex/hooks.json marketplace/plugins/p/hooks/hooks.json .pre-commit-config.yaml .pre-commit-hooks.yaml docs/setup/settings-template.json; do
  change "$f"
  out="$(run_is "$range")"
  if grepq "$out" "$UWH"; then pass "$f -> test-unwired-hooks.sh (scan root)"; else fail "unwired-hooks suite not selected for $f: $out"; fi
done
wiring_entries="$(awk '/^WIRING=\(/{on=1;next} on&&/^\)/{exit} on{gsub(/^[ \t]+|[ \t]+$/,"");print}' "$REPO_ROOT/scripts/testing/check-unwired-hooks.sh")"
if [ -z "$wiring_entries" ]; then fail "could not read WIRING from check-unwired-hooks.sh"; fi
while IFS= read -r f; do
  [ -n "$f" ] || continue
  mkdir -p "$FX/$(dirname "$f")"
  change "$f"
  out="$(run_is "$range")"
  if grepq "$out" "$UWH"; then pass "WIRING entry $f -> test-unwired-hooks.sh (parity)"; else fail "WIRING entry $f has no scan_roots row for test-unwired-hooks.sh: $out"; fi
done <<< "$wiring_entries"
mkf scripts/testing/test-documented-commands.sh 'echo documented'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: documented-commands fixture"
mkdir -p "$FX/.claude/commands" "$FX/.claude/skills/s" "$FX/docs/deep" "$FX/scripts/cr"
DCS='^scripts/testing/test-documented-commands\.sh$'
for f in .claude/skills/s/SKILL.md SKILL.md docs/deep/page.md .claude/commands/c.md scripts/hooks/dc-hook.sh scripts/cr/README.md; do
  change "$f"
  out="$(run_is "$range")"
  if grepq "$out" "$DCS"; then pass "WB a ${f##*/} change lists the documented-commands suite ($f)"; else fail "WB documented-commands suite not selected for $f: $out"; fi
done
change scripts/lib/dc-other.sh
out="$(run_is "$range")"; rc=$?
if [ "$rc" -ne 0 ]; then fail "WB documented-commands control: the selection itself failed, rc=$rc: $out"; elif grepq "$out" "$DCS"; then fail "WB documented-commands suite selected for a library file: $out"; else pass "WB a library file does not list the documented-commands suite"; fi
git -C "$FX" rm -q scripts/testing/test-documented-commands.sh SKILL.md .claude/skills/s/SKILL.md
git -C "$FX" commit -q -m "chore: drop the documented-commands fixture"
git -C "$FX" mv scripts/hooks/brand-new-guard.sh scripts/hooks/renamed-guard.sh
git -C "$FX" commit -q -m "chore: rename hook"
range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
out="$(run_is "$range")"
if grepq "$out" "$UWH"; then pass "a renamed hook file -> test-unwired-hooks.sh"; else fail "rename of a hook not selected: $out"; fi
change docs/setup/unrelated.md
out="$(run_is "$range")"
if ! grepq "$out" "$UWH"; then pass "a file outside hooks and wiring does not list test-unwired-hooks.sh"; else fail "unwired-hooks over-selected: $out"; fi

NPM=scripts/hooks/test-check-npm-licenses\\.sh
PCR=scripts/cr/test-pr-check-run\\.sh
LSP=scripts/lanes/test-launch-site-profiles\\.sh
mkf scripts/hooks/test-check-npm-licenses.sh 'echo npm'
mkf scripts/cr/test-pr-check-run.sh 'echo pcr'
mkf scripts/lanes/test-launch-site-profiles.sh 'echo lsp'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: veto fixtures"
mkdir -p "$FX/tools/new" "$FX/tools/node_modules/dep" "$FX/scripts/lanes/bench/fixtures/x" "$FX/scripts/handover" "$FX/scripts/lanes/dist" "$FX/scripts/a"
change tools/new/package.json
out="$(run_is "$range")"
if grepq "$out" "^${NPM}\$"; then pass "a new package.json -> test-check-npm-licenses.sh"; else fail "npm-licenses row missed: $out"; fi
change tools/node_modules/dep/package.json
out="$(run_is "$range")"
if ! grepq "$out" "^${NPM}\$"; then pass "a node_modules package.json does not select npm-licenses"; else fail "npm-licenses veto (node_modules) missed: $out"; fi
change scripts/lanes/bench/fixtures/x/package.json
out="$(run_is "$range")"
if ! grepq "$out" "^${NPM}\$"; then pass "a bench-fixtures package.json does not select npm-licenses"; else fail "npm-licenses veto (fixtures) missed: $out"; fi
change scripts/a/tool.sh
out="$(run_is "$range")"
if grepq "$out" "^${PCR}\$" && grepq "$out" "^${LSP}\$"; then pass "a scripts/a/tool.sh selects pr-check-run and launch-site-profiles"; else fail "scripts/*.sh rows lost: $out"; fi
change scripts/a/test-foo.sh
out="$(run_is "$range")"
if ! grepq "$out" "^${LSP}\$"; then pass "scripts/a/test-foo.sh does not select launch-site-profiles"; else fail "launch-site veto (test-*) missed: $out"; fi
if grepq "$out" "^${PCR}\$"; then pass "scripts/a/test-foo.sh still selects pr-check-run (its walk reads it)"; else fail "pr-check-run over-vetoed scripts/a/test-foo.sh: $out"; fi
change scripts/cr/test-foo.sh
out="$(run_is "$range")"
if ! grepq "$out" "^${PCR}\$"; then pass "scripts/cr/test-foo.sh does not select pr-check-run"; else fail "pr-check-run veto (scripts/cr/test-*) missed: $out"; fi
change scripts/lanes/dist/gen.sh
out="$(run_is "$range")"
if ! grepq "$out" "^${LSP}\$"; then pass "a dist/ file does not select launch-site-profiles"; else fail "launch-site veto (dist) missed: $out"; fi
if grepq "$out" "^${PCR}\$"; then pass "a dist/ file still selects pr-check-run"; else fail "pr-check-run lost dist/ file: $out"; fi

WS5=scripts/parity/test-ws5-invariants\\.sh
mkf scripts/parity/test-ws5-invariants.sh 'echo ws5'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: ws5 fixture"
mkdir -p "$FX/scripts/telegram" "$FX/tools/ws5"
for ws5_src in scripts/telegram/break-glass.sh tools/ws5/a.mjs tools/ws5/b.ts tools/ws5/c.js tools/ws5/d.cjs tools/ws5/e.bash tools/ws5/j.JS tools/ws5/k.SH; do
  change "$ws5_src" || { fail "fixture setup failed for $ws5_src"; continue; }
  out="$(run_is "$range")"
  if grepq "$out" "^${WS5}\$"; then pass "a one-file change to $ws5_src selects test-ws5-invariants.sh"; else fail "WS5 not selected for $ws5_src: $out"; fi
done
for ws5_skip in scripts/telegram/test-break-glass.sh tools/ws5/data.tsv tools/ws5/f.test.ts tools/ws5/g.test.mjs tools/ws5/h.test.js tools/ws5/i.test.cjs; do
  change "$ws5_skip" || { fail "fixture setup failed for $ws5_skip"; continue; }
  out="$(run_is "$range")"
  if ! grepq "$out" "^${WS5}\$"; then pass "$ws5_skip (skipped by WS5's own scan) does not select test-ws5-invariants.sh"; else fail "WS5 over-selected for $ws5_skip: $out"; fi
done
if change scripts/parity/test-ws5-invariants.sh; then
  out="$(run_is "$range")"
  if grepq "$out" "^${WS5}\$"; then pass "a change to test-ws5-invariants.sh itself selects it (the test-* veto does not hide it)"; else fail "WS5 self-change not selected: $out"; fi
else
  fail "fixture setup failed for the WS5 self-change"
fi

GC=scripts/cr/test-cr-guarded-closure\\.sh
mkf scripts/cr/test-cr-guarded-closure.sh 'echo gc'
mkf scripts/cr/pr-check-context.sh 'cr_guarded="scripts/cr scripts/lib
scripts/lanes/worker-pr-open.sh"'
mkf scripts/lanes/worker-pr-open.sh 'bash "$d/../handover/chief-kit/worker-jira-status.sh"'
mkf scripts/lanes/unrelated.sh 'echo unrelated'
mkf scripts/handover/chief-kit/worker-jira-status.sh 'echo jira'
mkf scripts/handover/chief-kit/tracker.py 'print(1)'
mkf scripts/cr/test-names-tracker.sh 'grep -q tracker.py x'
mkf .agents/skills/pr-check/SKILL.md 'runbook'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: guarded-closure fixtures"
change scripts/lanes/worker-pr-open.sh
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "a guarded file (worker-pr-open.sh) -> test-cr-guarded-closure.sh"; else fail "guarded file missed: $out"; fi
change scripts/handover/chief-kit/worker-jira-status.sh
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "the #1851 shape: an unguarded file a guarded file names -> test-cr-guarded-closure.sh"; else fail "#1851 shape missed: $out"; fi
change .agents/skills/pr-check/SKILL.md
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "the runbook twin -> test-cr-guarded-closure.sh"; else fail "runbook seed missed: $out"; fi
change scripts/handover/chief-kit/tracker.py
out="$(run_is "$range")"
if ! grepq "$out" "^${GC}\$"; then pass "tracker.py (named only by a guarded test, reached by no guarded file) does not select the closure suite"; else fail "closure row over-selected tracker.py: $out"; fi
change scripts/lanes/unrelated.sh
out="$(run_is "$range")"
if ! grepq "$out" "^${GC}\$"; then pass "an unreferenced scripts/lanes file does not select the closure suite"; else fail "closure row over-selected scripts/lanes: $out"; fi

moved_places="cr-scores.sh cr-tune.sh coderabbit-count.mjs standards-cadence.sh known-findings.sh
  known-findings.json critics.json perspectives/evidence-claim.md perspectives/outside-security.md
  install-cr-gate.sh set-impl-family.sh blast-scope.cjs critic-pair.cjs single-family.sh
  claude-floor.mjs"
for f in $moved_places perspectives/not-moved.md; do mkf "scripts/handover/$f" 'moved'; done
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: moved review files"
for f in $moved_places; do
  change "scripts/handover/$f"
  out="$(run_is "$range")"
  if grepq "$out" "^${GC}\$"; then pass "moved review file scripts/handover/$f -> test-cr-guarded-closure.sh"; else fail "moved review file missed: scripts/handover/$f: $out"; fi
done
change scripts/handover/perspectives/not-moved.md
out="$(run_is "$range")"
if ! grepq "$out" "^${GC}\$"; then pass "a page that did not move does not select the closure suite"; else fail "closure row over-selected scripts/handover/perspectives: $out"; fi

mkf scripts/lib/brand-new.sh 'echo new'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: arm-1 fixture"
change scripts/lib/brand-new.sh
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "arm 1 alone: a file inside a guarded dir that nothing names -> closure suite"; else fail "arm 1 alone missed: $out"; fi
mkf scripts/lanes/names-tg.sh 'bash "$d/../telegram/status.sh"'
mkf scripts/telegram/status.sh 'echo status'
mkf scripts/cr/pr-check-context.sh 'cr_guarded="scripts/cr scripts/lib
scripts/lanes/worker-pr-open.sh scripts/lanes/names-tg.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: telegram fixtures"
change scripts/telegram/status.sh
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "arm 2 beyond handover/lanes/lib: scripts/telegram/status.sh -> closure suite"; else fail "telegram edge missed: $out"; fi
git -C "$FX" rm -q scripts/cr/pr-check-context.sh
git -C "$FX" commit -q -m "chore: drop pr-check-context.sh"
change scripts/lanes/unrelated.sh
out="$(run_is "$range")"
if grepq "$out" "^${GC}\$"; then pass "a head with no pr-check-context.sh still selects the closure suite"; else fail "closure suite skipped on an unreadable guarded set: $out"; fi

BIG="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG"' EXIT
(
    fixture_enter_git_init_dir "$BIG" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
    mkdir -p scripts/bulk
    pad="$(printf 'p%.0s' $(seq 1 100))"
    i=0
    while [ "$i" -lt 1500 ]; do
        : > "scripts/bulk/filler-${i}-${pad}.txt"
        i=$((i + 1))
    done
    printf '# big-target\n' > scripts/big-target.sh
    printf 'bash scripts/big-target.sh\n' > scripts/test-big.sh
    printf 'echo self\n' > scripts/test-self.sh
    git add -A
    git commit -q -m "chore: big base"
    printf '# changed\n' >> scripts/big-target.sh
    printf '# changed\n' >> scripts/test-self.sh
    git add -A
    git commit -q -m "fix: change big-target and a suite"
)
big_range="$(git -C "$BIG" rev-parse HEAD~1)..$(git -C "$BIG" rev-parse HEAD)"
probe="$BIG/.fsize-probe"
( ulimit -f 1; trap '' XFSZ; head -c 4096 /dev/zero > "$probe" ) 2>/dev/null
if [ "$(wc -c < "$probe" 2>/dev/null | tr -d ' ')" -ge 4096 ] 2>/dev/null; then
    echo "SKIP 36: this platform does not enforce ulimit -f"
else
    out="$( cd "$BIG" && bash "$IS" "$big_range" 2>/dev/null )"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "$(printf 'scripts/test-big.sh\nscripts/test-self.sh')" ]; then pass "big fixture, room to write: the suite naming big-target.sh and the changed suite are listed (control)"; else fail "big fixture control: rc=$rc out=$out"; fi
    out="$( cd "$BIG" && ulimit -f 40 && trap '' XFSZ && bash "$IS" "$big_range" 2>/dev/null )"; rc=$?
    if [ "$rc" -ne 0 ] && [ -z "$out" ]; then pass "a temp write that fails -> non-zero rc and no list (not a short list at rc0)"; else fail "failing temp write: rc=$rc out=$out"; fi
    err="$( cd "$BIG" && ulimit -f 40 && trap '' XFSZ && bash "$IS" "$big_range" 2>&1 >/dev/null )"
    if grepq "$err" 'cannot trust the impacted list'; then pass "the failed temp write is named on stderr"; else fail "failing temp write not named: $err"; fi
fi

SHIM3="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3"' EXIT
printf '#!/usr/bin/env bash\nd="$(%s "$@")" || exit $?\nif [ -n "${PRECREATE_DIR:-}" ]; then mkdir "$d/$PRECREATE_DIR" || exit 1; fi\nif [ -n "${PRECREATE_FULL:-}" ]; then ln -s /dev/full "$d/$PRECREATE_FULL" || exit 1; fi\nprintf "%%s\\n" "$d"\n' "$(command -v mktemp)" > "$SHIM3/mktemp"
chmod +x "$SHIM3/mktemp"
change scripts/lib/clo-lib.sh
out="$( cd "$FX" && PRECREATE_DIR=unused PATH="$SHIM3:$PATH" bash "$IS" "$range" 2>"$SHIM3/err" )"; rc=$?
if [ "$rc" -eq 0 ] && [ -n "$out" ] && [ ! -s "$SHIM3/err" ]; then pass "unused scratch directory: shim permits rc 0 and a non-empty list (36a control)"; else fail "36a control: rc=$rc out=$out err=$(cat "$SHIM3/err")"; fi
while IFS='|' read -r name step; do
    out="$( cd "$FX" && PRECREATE_DIR="$name" PATH="$SHIM3:$PATH" bash "$IS" "$range" 2>"$SHIM3/err" )"; rc=$?
    err="$(cat "$SHIM3/err")"
    if [ "$rc" -eq 2 ] && [ -z "$out" ] && grepq "$err" -F "impacted-suites: $step failed — cannot trust the impacted list"; then pass "scratch '$name' cannot open -> rc 2, no list, named step"; else fail "scratch '$name': rc=$rc out=$out err=$err (wanted $step)"; fi
done <<'EOF'
tree|writing the tree listing
changed|writing the changed-file list
suites|creating the suite list
patterns|writing a needle
found|recording a scan-root suite
seen|seeding the source closure
front|seeding the source closure
srcpats|writing a source-edge pattern
asgpats|writing an assignment pattern
dirpats|writing a directive pattern
hit.src|creating the walking the source closure hit list
hit.dir|creating the reading shellcheck source directives hit list
hit.asg|creating the reading variable assignments hit list
narrow.cand|creating the walking the source closure candidate list
narrow.hits|creating the walking the source closure result file
narrow.rel|reading the walking the source closure candidates
narrow.reg|creating the walking the source closure candidate list
narrow.irr|creating the walking the source closure candidate list
narrow.lines|creating the walking the source closure candidate list
narrow.tagged|reading the walking the source closure candidates
narrow.dirs.txt|listing the walking the source closure scratch directories
narrow.dirs|converting the walking the source closure scratch directory list
importers|creating the importer list
import-edges|creating the import index
import.lines|reading the importer lines
tree.modes|listing the tree modes
attr.nonreg|finding the non-regular attribute files
src.out|merging source-closure hits
next|growing the source closure
varsrc.raw|creating the variable-sourcer list
varsrc|listing variable-sourcing files
content-rules|writing the content rules
grep.out|creating the searching the suites for the changed files hit list
EOF
out="$( cd "$FX" && PRECREATE_DIR=shell PATH="$SHIM3:$PATH" bash "$IS" "$range" --shell 2>"$SHIM3/err" )"; rc=$?
err="$(cat "$SHIM3/err")"
if [ "$rc" -eq 2 ] && [ -z "$out" ] && grepq "$err" -F 'impacted-suites: creating the shell-suite list failed'; then pass "--shell: filter file cannot open -> rc 2, no list, named step"; else fail "--shell filter file: rc=$rc out=$out err=$err"; fi
out="$( cd "$FX" && PRECREATE_DIR=impacted PATH="$SHIM3:$PATH" bash "$IS" "$range" 2>"$SHIM3/err" )"; rc=$?
err="$(cat "$SHIM3/err")"
if [ "$rc" -eq 2 ] && [ -z "$out" ] && grepq "$err" -F 'impacted-suites: sorting the impacted list failed'; then pass "impacted-list file cannot open -> rc 2, no list, named step"; else fail "impacted-list file: rc=$rc out=$out err=$err"; fi

if [ -c /dev/full ]; then
    ( cd "$FX" && bash "$IS" "$range" >/dev/full 2>"$SHIM3/err" ); rc=$?
    err="$(cat "$SHIM3/err")"
    if [ "$rc" -eq 2 ] && grepq "$err" -F 'impacted-suites: listing the impacted suites failed'; then pass "final stdout write fails -> rc 2, named listing step"; else fail "final stdout write: rc=$rc err=$err"; fi
else
    echo "SKIP 36b: /dev/full is unavailable on this platform"
fi

run_is_err() { ( cd "$FX" && { bash "$IS" "$@" >/dev/null; } 2>&1 ); }
err="$(run_is_err)"
if ( cd "$FX" && bash "$IS" >/dev/null 2>&1 ); then
    fail "no-arg run with no default ref exited 0"
else
    pass "no-arg run with no default ref exits non-zero"
fi
if grepq "$err" -F 'git fetch origin'; then pass "no default ref: error names the filled fetch command"; else fail "no default ref: no fetch command in: $err"; fi
mb_sha="$(git -C "$FX" rev-parse HEAD)"
git -C "$FX" update-ref refs/remotes/origin/main "$mb_sha"
change scripts/machine-setup/uninstall-plugins.sh
want="$(run_is "${mb_sha}..HEAD")"
got="$(run_is)"
if [ -n "$want" ] && [ "$got" = "$want" ]; then pass "no-arg run lists the same suites as merge-base..HEAD"; else fail "no-arg output differs: want [$want] got [$got]"; fi
err="$(run_is_err)"
if grepq "$err" -F "${mb_sha}..HEAD"; then pass "no-arg run prints the chosen range to stderr"; else fail "chosen range not on stderr: $err"; fi
err="$(run_is_err "${mb_sha}..HEAD")"
if [ -z "$err" ]; then pass "explicit range: stderr unchanged (empty)"; else fail "explicit range wrote to stderr: $err"; fi
git -C "$FX" update-ref refs/remotes/origin/trunk "$(git -C "$FX" rev-parse HEAD~3)"
git -C "$FX" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
trunk_mb="$(git -C "$FX" rev-parse HEAD~3)"
err="$(run_is_err)"
if grepq "$err" -F "${trunk_mb}..HEAD"; then pass "origin/HEAD's target is the default branch"; else fail "origin/HEAD ignored: $err"; fi
git -C "$FX" symbolic-ref -d refs/remotes/origin/HEAD
orphan="$(git -C "$FX" commit-tree -m orphan "$(git -C "$FX" mktree </dev/null)")"
git -C "$FX" update-ref refs/remotes/origin/main "$orphan"
err="$(run_is_err)"
if ( cd "$FX" && bash "$IS" >/dev/null 2>&1 ); then
    fail "no-arg run with no merge-base exited 0"
else
    pass "no-arg run with no merge-base exits non-zero"
fi
if grepq "$err" -F 'pass an explicit range' && ! grepq "$err" -F 'unshallow'; then pass "unrelated history: error asks for an explicit range, not --unshallow"; else fail "unrelated history: wrong remedy in: $err"; fi
SHD="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3"' EXIT
exit_trap="$(trap -p EXIT)"
if grepq "$exit_trap" -F '"$BIG"' && grepq "$exit_trap" -F '"$SHIM3"'; then pass "active EXIT trap retains BIG and SHIM3 cleanup"; else fail "active EXIT trap drops earlier fixtures: $exit_trap"; fi
SH="$SHD/c"
git clone -q --depth 1 "file://$FX" "$SH"
git -C "$SH" symbolic-ref -d refs/remotes/origin/HEAD
git -C "$SH" update-ref refs/remotes/origin/main "$(git -C "$SH" -c user.name=t -c user.email=t@e commit-tree -m orphan "$(git -C "$SH" mktree </dev/null)")"
err="$( ( cd "$SH" && { bash "$IS" >/dev/null; } 2>&1 ) )"
if grepq "$err" -F 'git fetch --unshallow origin'; then pass "shallow clone: error names git fetch --unshallow origin"; else fail "shallow clone: no unshallow command in: $err"; fi
git -C "$FX" update-ref -d refs/remotes/origin/main

SHIM4="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4"' EXIT
REAL_GIT="$(command -v git)"
printf '#!/usr/bin/env bash\nif [ "${1:-}" = grep ]; then printf "%%s\\n" "$*" >> "%s/calls"; fi\nexec "%s" "$@"\n' "$SHIM4" "$REAL_GIT" > "$SHIM4/git"
chmod +x "$SHIM4/git"
printf 'bash "$d/lib/clo-lib.sh" \377\n' > "$FX/scripts/test-nonutf8.sh"
change scripts/lib/clo-lib.sh
ctl="$(run_is "$range")"
: > "$SHIM4/calls"
out="$( cd "$FX" && PATH="$SHIM4:$PATH" bash "$IS" "$range" 2>"$SHIM4/stderr" )"
if [ "$out" = "$ctl" ] && grepq "$out" '^scripts/test-clo-stem\.sh$'; then pass "git shim: same list, closure suite listed (37 control)"; else fail "37 control: $out [stderr: $(head -c 600 "$SHIM4/stderr")]"; fi
OLD_IS_SHA=dd22dd9f51730a1cac08ab7593f0e639160829a1
mkdir -p "$SHIM4/oldcr"
if ! git -C "$(dirname "$IS")" cat-file -e "$OLD_IS_SHA^{commit}" 2>/dev/null; then
    pass "old-selector control not run: $OLD_IS_SHA is not in this clone (shallow)"
elif ! cp "$(dirname "$IS")/anchor-handoff.sh" "$SHIM4/oldcr/anchor-handoff.sh"; then
    fail "old-selector control setup: cannot copy anchor-handoff.sh"
elif ! git -C "$(dirname "$IS")" show "$OLD_IS_SHA:scripts/cr/impacted-suites.sh" > "$SHIM4/oldcr/impacted-suites.sh"; then
    fail "old-selector control setup: $OLD_IS_SHA is present but its selector could not be read"
else
    { old_out="$( cd "$FX" && env LC_ALL=C bash "$SHIM4/oldcr/impacted-suites.sh" "$range" )"; } 2>/dev/null
    cmp_out="$(grep -vxF scripts/parity/test-ws5-invariants.sh <<< "$out")"
    if [ "$old_out" = "$cmp_out" ] && [ -n "$old_out" ]; then pass "same list as the pre-change selector (old-selector control)"; else fail "old selector differs: old=[$old_out] new=[$out]"; fi
fi
if grepq "$out" '^scripts/test-nonutf8\.sh$'; then pass "a suite line with a non-UTF-8 byte is still matched"; else fail "non-UTF-8 suite not listed: $out"; fi
mkf scripts/cr/pr-check-context.sh 'cr_guarded="scripts/cr scripts/lib
scripts/lanes/worker-pr-open.sh scripts/lanes/names-tg.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: restore pr-check-context.sh for 37b"
change scripts/telegram/status.sh
ctl="$(run_is "$range")"
if grepq "$ctl" -Fx scripts/cr/test-cr-guarded-closure.sh; then pass "37b control: a file a guarded file names selects the closure suite through the guarded search"; else fail "37b control: $ctl"; fi
mkdir -p "$SHIM4/trbin"
REAL_TR="$(command -v tr)"
printf '#!/usr/bin/env bash\nif [ "$#" -eq 2 ] && [ "$1" = "\\n" ] && [ "$2" = " " ]; then exit 1; fi\nexec "%s" "$@"\n' "$REAL_TR" > "$SHIM4/trbin/tr"
chmod +x "$SHIM4/trbin/tr"
out="$( cd "$FX" && PATH="$SHIM4/trbin:$PATH" bash "$IS" "$range" 2>/dev/null )"; rc=$?
err="$( cd "$FX" && PATH="$SHIM4/trbin:$PATH" bash "$IS" "$range" 2>&1 >/dev/null )"
if [ "$rc" -eq 2 ] && [ -z "$out" ] && grepq "$err" -F 'impacted-suites: converting the guarded pathspecs failed — cannot trust the impacted list'; then pass "37b a failing guarded-pathspec conversion exits 2 through io_fail, listing nothing"; else fail "37b guarded-pathspec conversion: rc=$rc out=$out err=$err"; fi
PREV_IS_SHA=093218b3d9ed4eadb8d6eff8d67949d72aabb031
mkdir -p "$SHIM4/prevcr"
if ! git -C "$(dirname "$IS")" cat-file -e "$PREV_IS_SHA^{commit}" 2>/dev/null; then
    pass "git-grep-read control not run: $PREV_IS_SHA is not in this clone (shallow)"
elif ! cp "$(dirname "$IS")/anchor-handoff.sh" "$SHIM4/prevcr/anchor-handoff.sh" || ! git -C "$(dirname "$IS")" show "$PREV_IS_SHA:scripts/cr/impacted-suites.sh" > "$SHIM4/prevcr/impacted-suites.sh"; then
    fail "git-grep-read control setup: cannot read $PREV_IS_SHA"
else
    SM="$(fixture_mktemp_dir)" || exit 1
    trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "$SM"' EXIT
    (
        fixture_enter_git_init_dir "$SM" || exit 1
        git init -q
        git config user.email t@e
        git config user.name t
    )
    mkdir -p "$SM/scripts/lib" "$SM/scripts/deep/er"
    for n in 1 2 3; do printf '# lib\n' > "$SM/scripts/lib/smlib-$n.sh"; done
    for s in 1 2 3 4 5 6; do printf 'x="$d/lib/smlib-%s.sh"\n' $(( s % 3 + 1 )) > "$SM/scripts/test-sm-$s.sh"; done
    printf 'x="$d/lib/smlib-1.sh"\n' > "$SM/scripts/deep/er/test-sm-deep.sh"
    git -C "$SM" add -A
    git -C "$SM" commit -q -m "chore: base"
    for n in 1 2 3; do printf '# changed\n' >> "$SM/scripts/lib/smlib-$n.sh"; done
    git -C "$SM" add -A
    git -C "$SM" commit -q -m "fix: libs"
    smrange="$(git -C "$SM" rev-parse HEAD~1)..$(git -C "$SM" rev-parse HEAD)"
    prev_out="$( cd "$SM" && bash "$SHIM4/prevcr/impacted-suites.sh" "$smrange" 2>/dev/null )"
    sm_out="$( cd "$SM" && bash "$IS" "$smrange" 2>/dev/null )"
    if [ "$prev_out" = "$sm_out" ] && [ "$(grep -c . <<< "$sm_out")" -eq 7 ]; then pass "the grep -E -f read lists the same suites as the git grep -E -f read it replaced"; else fail "grep -E -f read differs from the git grep read: prev=[$prev_out] new=[$sm_out]"; fi
fi
full_pass="$(grep -F -e ' -E ' "$SHIM4/calls" | grep -F -e ' -f ' | grep -v -F -e '--no-index')"
if [ -s "$SHIM4/calls" ] && [ -z "$full_pass" ]; then pass "no full-tree git grep -E -f: every pattern-file pass is --no-index over the narrowed tree"; else fail "full-tree ERE -f pass: $(cat "$SHIM4/calls")"; fi

LARGE_N=320
for i in $(seq 1 "$LARGE_N"); do mkf "vendor/big/src/f$i.js" "// v$i"; done
for i in $(seq 1 120); do mkf "scripts/test-bulk-$i.sh" "bash \"\$d/lib/clo-lib.sh\"; echo f$i.js"; done
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: bulk base"
for i in $(seq 1 "$LARGE_N"); do printf '// changed\n' >> "$FX/vendor/big/src/f$i.js"; done
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: bulk vendored change"
range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
t0=$SECONDS
out="$(run_is "$range")"; rc=$?
elapsed=$((SECONDS - t0))
if [ "$rc" -eq 0 ] && [ "$elapsed" -le 90 ] && grepq "$out" '^scripts/test-bulk-1\.sh$' && grepq "$out" '^scripts/test-bulk-120\.sh$'; then pass "a $LARGE_N-file diff finishes in ${elapsed}s (budget 90s) and lists its impacted suites"; else fail "large diff: rc=$rc elapsed=${elapsed}s lines=$(printf '%s\n' "$out" | wc -l)"; fi

for i in $(seq 1 40); do mkf "vendor/imp/m$i.js" "import x from './clo-lib'; // m$i"; done
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: importer files"
change scripts/lib/clo-lib.sh
SC="$SHIM4/showcount"
mkdir -p "$SC"
printf '#!/usr/bin/env bash\nif [ "${1:-}" = show ]; then echo x >> "%s/shows"; fi\nexec "%s" "$@"\n' "$SC" "$REAL_GIT" > "$SC/git"
chmod +x "$SC/git"
ctl="$(run_is "$range")"
: > "$SC/shows"
out="$( cd "$FX" && PATH="$SC:$PATH" bash "$IS" "$range" 2>"$SC/stderr" )"
n_show="$(wc -l < "$SC/shows" | tr -d ' ')"
if [ "$out" = "$ctl" ] && grepq "$out" '^scripts/test-bulk-120\.sh$'; then pass "git show shim: same list, a bulk suite listed (37a2 control)"; else fail "37a2 control: $out [stderr: $(head -c 600 "$SC/stderr")]"; fi
if [ "$n_show" -le 12 ]; then pass "160 candidates and importers cost $n_show git show calls (bound 12)"; else fail "git show calls follow the candidate count: $n_show (bound 12)"; fi

mkf scripts/test-export-ignored.sh 'bash "$d/lib/clo-lib.sh"'
printf 'scripts/test-export-ignored.sh export-ignore\n' > "$FX/.gitattributes"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: export-ignored suite"
change scripts/lib/clo-lib.sh
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-export-ignored\.sh$' && grepq "$out" '^scripts/test-bulk-120\.sh$'; then pass "a suite git archive leaves out is listed beside the unpacked ones"; else fail "export-ignored suite not listed: $out"; fi

mkf scripts/lib/pymod.py 'X = 1'
mkf scripts/pyuser.py 'import pymod'
mkf scripts/test-pyuser.sh 'python3 "$d/pyuser.py"'
mkf scripts/lib/jsmod.mjs 'export const X = 1;'
mkf scripts/jsuser.mjs "import { X } from './lib/jsmod.mjs';"
mkf scripts/test-jsuser.sh 'node "$d/jsuser.mjs"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: python and js importers"
GRL="$SHIM4/grepcfg"
mkdir -p "$GRL"
printf '#!/usr/bin/env bash\nexec "%s" -c grep.lineNumber=true -c grep.column=true "$@"\n' "$REAL_GIT" > "$GRL/git"
chmod +x "$GRL/git"
for chg in scripts/lib/pymod.py:test-pyuser scripts/lib/jsmod.mjs:test-jsuser; do
    change "${chg%%:*}"
    out="$(run_is "$range")"
    if grepq "$out" "^scripts/${chg##*:}\\.sh\$"; then pass "${chg%%:*}: the suite naming only its importer is listed"; else fail "import closure of ${chg%%:*}: $out"; fi
    out="$( cd "$FX" && PATH="$GRL:$PATH" bash "$IS" "$range" 2>/dev/null )"
    if grepq "$out" "^scripts/${chg##*:}\\.sh\$"; then pass "${chg%%:*}: still listed with grep.lineNumber and grep.column set"; else fail "import closure of ${chg%%:*} under grep.* settings: $out"; fi
done

mkf scripts/pa/cost.js 'export const c = 1;'
mkf scripts/pb/cost.js 'export const c = 2;'
mkf scripts/pb/uses-cost.test.js "import { c } from './cost';"
mkf scripts/pa/same-cost.test.js "import { c } from './cost';"
mkf scripts/pa/shared/cost.ts 'export const c = 3;'
mkf scripts/pa/up-cost.test.ts "import { c } from './shared/cost.js';"
mkf scripts/pa/deep/up-cost.test.ts "import { c } from '../shared/cost';"
mkf scripts/pa/shared/idx/index.ts 'export const i = 1;'
mkf scripts/pa/dir-idx.test.ts "import { i } from './shared/idx';"
mkf scripts/pa/deep/dir-idx.test.ts "import { i } from '../shared/idx/index.js';"
mkf scripts/pa/dyn-cost.test.js "const m = await import('./cost.js');"
mkf scripts/pa/req-cost.test.js "const m = require('./cost');"
mkf scripts/pa/pkg-cost.test.js "import { c } from '@scope/pkg/cost';"
mkf scripts/pa/join-cost.test.js "const m = require(path.join(root, '../x/cost'));"
mkf scripts/pk/src/zed.ts 'export const z = 1;'
mkf scripts/pk/tests/uses-zed.test.js "import { z } from '../dist/zed.js';"
mkf scripts/pk/tests/other.test.js "import { z } from '../dist/other.js';"
mkf scripts/pk/src/dirmod/index.ts 'export const d = 1;'
mkf scripts/pk/tests/uses-dirmod.test.js "const d = require('../dist/dirmod');"
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: same-stem js modules in two directories"
change scripts/pk/src/zed.ts
out="$(run_is "$range")"
if grepq "$out" '^scripts/pk/tests/uses-zed\.test\.js$' && ! grepq "$out" 'pk/tests/other\.test\.js'; then pass "js import by full path: a src module reaches the suite importing its built dist twin, and only that one"; else fail "js built-output import mis-listed: $out"; fi
change scripts/pk/src/dirmod/index.ts
out="$(run_is "$range")"
if grepq "$out" '^scripts/pk/tests/uses-dirmod\.test\.js$'; then pass "js import by full path: a src directory index reaches the suite importing its built dist directory"; else fail "js built-output directory import under-listed: $out"; fi
change scripts/pa/cost.js
out="$(run_is "$range")"
if ! grepq "$out" '^scripts/pb/uses-cost\.test\.js$'; then pass "js import by full path: a same-stem module in another directory is not listed"; else fail "js stem collision over-listed: $out"; fi
if grepq "$out" '^scripts/pa/same-cost\.test\.js$' && grepq "$out" '^scripts/pa/dyn-cost\.test\.js$' && grepq "$out" '^scripts/pa/req-cost\.test\.js$'; then pass "js import by full path: a same-directory import (static, dynamic, require) stays listed"; else fail "js same-directory import under-listed: $out"; fi
if grepq "$out" '^scripts/pa/pkg-cost\.test\.js$' && grepq "$out" '^scripts/pa/join-cost\.test\.js$'; then pass "js import by full path: a package specifier and a computed path keep the stem match"; else fail "js non-relative import under-listed: $out"; fi
change scripts/pa/shared/cost.ts
out="$(run_is "$range")"
if grepq "$out" '^scripts/pa/up-cost\.test\.ts$' && grepq "$out" '^scripts/pa/deep/up-cost\.test\.ts$'; then pass "js import by full path: a nested and a parent-relative import stay listed"; else fail "js relative import under-listed: $out"; fi
if ! grepq "$out" '^scripts/pa/same-cost\.test\.js$'; then pass "js import by full path: ./cost in another directory does not reach shared/cost.ts"; else fail "js nested stem collision over-listed: $out"; fi
change scripts/pa/shared/idx/index.ts
out="$(run_is "$range")"
if grepq "$out" '^scripts/pa/dir-idx\.test\.ts$' && grepq "$out" '^scripts/pa/deep/dir-idx\.test\.ts$'; then pass "js import by full path: a directory import and an index.js import reach index.ts"; else fail "js directory index import under-listed: $out"; fi

mkf -dash-lib.sh 'source "$d/lib/clo-lib.sh"'
mkf scripts/test-names-dash.sh 'bash "$d/../-dash-lib.sh"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: dash-named sourcer"
change scripts/lib/clo-lib.sh
out="$( cd "$FX" && bash "$IS" "$range" 2>"$SC/dash.err" )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^scripts/test-names-dash\.sh$'; then pass "a sourcer named -dash-lib.sh is not read as an option: the suite naming it is listed"; else fail "dash-named candidate: rc=$rc err=$(head -c 400 "$SC/dash.err")"; fi

printf 'import pymod\n\000\n' > "$FX/scripts/binuser.py"
mkf scripts/test-binuser.sh 'python3 "$d/binuser.py"'
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: python importer holding a NUL byte"
change scripts/lib/pymod.py
out="$(run_is "$range")"
if grepq "$out" '^scripts/test-binuser\.sh$'; then pass "an importer git calls binary still indexes its import lines"; else fail "binary importer dropped: $out"; fi

if [ -c /dev/full ]; then
    change scripts/lib/clo-lib.sh
    for name in narrow.reg narrow.irr; do
        out="$( cd "$FX" && PRECREATE_FULL="$name" PATH="$SHIM3:$PATH" bash "$IS" "$range" 2>"$SHIM3/err" )"; rc=$?
        err="$(cat "$SHIM3/err")"
        if [ "$rc" -eq 2 ] && [ -z "$out" ] && grepq "$err" -F 'impacted-suites: recording a walking the source closure candidate failed'; then pass "$name rejects the write -> rc 2, no list, named step"; else fail "$name on /dev/full: rc=$rc out=$out err=$err"; fi
    done
else
    echo "SKIP split writes: /dev/full is unavailable on this platform"
fi

LONGNAME="scripts/test-$(printf 'x%.0s' $(seq 1 300)).sh"
long_blob="$(printf 'bash "$d/lib/clo-lib.sh"\n' | git -C "$FX" hash-object -w --stdin)"
git -C "$FX" update-index --add --cacheinfo "100644,$long_blob,$LONGNAME"
git -C "$FX" commit -q -m "chore: suite with an over-long name"
change scripts/lib/clo-lib.sh
out="$( cd "$FX" && bash "$IS" "$range" 2>"$SHIM4/long.err" )"; rc=$?
if [ "$rc" -ne 0 ] && grepq "$(cat "$SHIM4/long.err")" -F 'scratch copy of'; then pass "uncreatable scratch copy: exits $rc naming the file, not a short list at 0"; else fail "uncreatable scratch copy: rc=$rc err=$(cat "$SHIM4/long.err") out=$out"; fi

enc_blob="$(printf 'bash "$d/lib/clo-lib.sh"\n' | git -C "$FX" hash-object -w --stdin)"
git -C "$FX" update-index --add --cacheinfo "100644,$enc_blob,scripts/test-enc.sh"
git -C "$FX" commit -q -m "chore: suite naming clo-lib.sh"
attr_blob="$(printf 'scripts/test-enc.sh working-tree-encoding=UTF-16LE\n' | git -C "$FX" hash-object -w --stdin)"
lib_blob="$( { git -C "$FX" show HEAD:scripts/lib/clo-lib.sh; printf '# changed\n'; } | git -C "$FX" hash-object -w --stdin)"
git -C "$FX" update-index --add --cacheinfo "100644,$attr_blob,.gitattributes"
git -C "$FX" update-index --cacheinfo "100644,$lib_blob,scripts/lib/clo-lib.sh"
git -C "$FX" update-index --force-remove -- "$LONGNAME"
git -C "$FX" commit -q -m "fix: change clo-lib.sh and set an encoding attribute on the suite"
range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
out="$( cd "$FX" && bash "$IS" "$range" 2>"$SC/enc.err" )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^scripts/test-enc\.sh$'; then pass "a suite the head marks working-tree-encoding=UTF-16LE is still listed"; else fail "encoding attribute narrowed the list: rc=$rc out=$out err=$(head -c 400 "$SC/enc.err")"; fi

sym_blob="$(printf 'scripts/test-enc.sh working-tree-encoding=UTF-16LE' | git -C "$FX" hash-object -w --stdin)"
lib_blob="$( { git -C "$FX" show HEAD:scripts/lib/clo-lib.sh; printf '# changed again\n'; } | git -C "$FX" hash-object -w --stdin)"
git -C "$FX" update-index --cacheinfo "120000,$sym_blob,.gitattributes"
git -C "$FX" update-index --cacheinfo "100644,$lib_blob,scripts/lib/clo-lib.sh"
git -C "$FX" commit -q -m "fix: change clo-lib.sh again, the attribute file now a symlink"
range="$(git -C "$FX" rev-parse HEAD~1)..$(git -C "$FX" rev-parse HEAD)"
out="$( cd "$FX" && bash "$IS" "$range" 2>"$SC/enc.err" )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^scripts/test-enc\.sh$'; then pass "a suite a symlinked .gitattributes marks working-tree-encoding=UTF-16LE is still listed"; else fail "symlinked attribute file narrowed the list: rc=$rc out=$out err=$(head -c 400 "$SC/enc.err")"; fi

CX="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX"' EXIT
(
    fixture_enter_git_init_dir "$CX" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$CX/scripts/ci" "$CX/scripts/handover" "$CX/scripts/lib"
awk '{print} $0 == "SKIP_LIST=\"" {print "scripts/test-cx-vm.sh  # fixture: drives a VM"}' \
    "$REPO_ROOT/scripts/ci/run-shell-tests.sh" > "$CX/scripts/ci/run-shell-tests.sh"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$CX/scripts/handover/suite-coverage.sh"
: > "$CX/scripts/ci/suite-tiers.tsv"
printf '# lib\n' > "$CX/scripts/lib/cx-lib.sh"
for s in test-cx-a test-cx-b test-cx-c test-cx-vm; do printf 'bash "$d/lib/cx-lib.sh"\n' > "$CX/scripts/$s.sh"; done
printf "run('cx-lib.sh');\n" > "$CX/scripts/lib/cx.test.mjs"
git -C "$CX" add -A
git -C "$CX" commit -q -m "chore: base"
printf '# changed\n' >> "$CX/scripts/lib/cx-lib.sh"
printf '# changed\n' >> "$CX/scripts/test-cx-b.sh"
git -C "$CX" add -A
git -C "$CX" commit -q -m "fix: lib and one suite"
crange="$(git -C "$CX" rev-parse HEAD~1)..$(git -C "$CX" rev-parse HEAD)"
cx_check() { ( cd "$CX" && printf '%s\n' "$V_C" "$@" | bash "$IS" --check "$crange" 2>&1 ); }
V_A='SUITE scripts/test-cx-a.sh = CI'
V_B='SUITE scripts/test-cx-b.sh = PASS'
V_VM='SUITE scripts/test-cx-vm.sh = PASS'
V_JS='SUITE scripts/lib/cx.test.mjs = PASS'
V_C='SUITE scripts/test-cx-c.sh = PASS'
out="$(cx_check "$V_A" "$V_B" "$V_VM" "$V_JS")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 5 impacted, 0 without a verdict, 1 to CI'; then pass "T1 = CI accepted for an untouched PR-CI suite (1 to CI)"; else fail "T1 = CI: rc=$rc out=$out"; fi
out="$(cx_check "$V_A" "$V_B" 'SUITE scripts/test-cx-vm.sh = CI' "$V_JS")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/test-cx-vm.sh (not run in CI (SKIP_LIST)'; then pass "T2 a SKIP_LIST suite given = CI is refused"; else fail "T2 SKIP_LIST = CI: rc=$rc out=$out"; fi
out="$(cx_check "$V_A" 'SUITE scripts/test-cx-b.sh = CI' "$V_VM" "$V_JS")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/test-cx-b.sh (the PR changed it'; then pass "T2b a changed suite given = CI is refused"; else fail "T2b changed = CI: rc=$rc out=$out"; fi
out="$(cx_check "$V_A" "$V_B" "$V_VM" 'SUITE scripts/lib/cx.test.mjs = CI')"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 5 impacted, 0 without a verdict, 2 to CI' && ! grepq "$out" -F 'NOT ACCEPTED'; then pass "J1a an unchanged node --test suite given = CI is accepted without the plan"; else fail "J1a mjs = CI: rc=$rc out=$out"; fi
out="$( cd "$CX" && printf '%s\n' "$V_A" "$V_B" "$V_C" "$V_VM" "$V_JS" | HIMMEL_SUITES_LOCAL=1 bash "$IS" --check "$crange" 2>&1 )"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/test-cx-a.sh (HIMMEL_SUITES_LOCAL=1'; then pass "T4 HIMMEL_SUITES_LOCAL=1 refuses every = CI"; else fail "T4 local flag: rc=$rc out=$out"; fi
mv "$CX/scripts/test-cx-a.sh" "$CX/test-cx-a.sh.off"
out="$(cx_check "$V_A" "$V_B" "$V_VM" "$V_JS")"; rc=$?
mv "$CX/test-cx-a.sh.off" "$CX/scripts/test-cx-a.sh"
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/test-cx-a.sh (unknown'; then pass "T2c a suite suite-coverage.sh calls unknown is refused"; else fail "T2c unknown: rc=$rc out=$out"; fi
cp "$CX/scripts/handover/suite-coverage.sh" "$CX/sc.real"
printf '#!/usr/bin/env bash\necho "scripts/test-cx-a.sh: runs in PR CI (cap 60s)"\n' > "$CX/scripts/handover/suite-coverage.sh"
out="$(cx_check "$V_A" "$V_B" "$V_VM" "$V_JS" 'SUITE scripts/test-cx-c.sh = CI')"; rc=$?
cp "$CX/sc.real" "$CX/scripts/handover/suite-coverage.sh"
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/test-cx-c.sh (unknown' && ! grepq "$out" -F 'NOT ACCEPTED scripts/test-cx-a.sh'; then pass "T2d a path with no coverage line is refused as unknown"; else fail "T2d truncated coverage: rc=$rc out=$out"; fi

CG="$(fixture_mktemp_dir)" || exit 1
(
    fixture_enter_git_init_dir "$CG" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$CG/scripts/ci" "$CG/scripts/handover" "$CG/scripts/qa" "$CG/scripts/trustlisted" "$CG/scripts/model"
awk '{print} $0 == "SKIP_LIST=\"" {print "scripts/test-cg-vm.sh  # fixture: drives a VM"}' \
    "$REPO_ROOT/scripts/ci/run-shell-tests.sh" > "$CG/scripts/ci/run-shell-tests.sh"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$CG/scripts/handover/suite-coverage.sh"
printf '^scripts/trustlisted/\n' > "$CG/scripts/ci/ci-trust-paths.txt"
printf '^scripts/corefile/\n' > "$CG/scripts/ci/ci-trust-paths-core.txt"
printf '^scripts/pathfile/\n' > "$CG/scripts/ci/core-paths.txt"
printf '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/model/covered.sh"}]}}]}\n' > "$CG/scripts/qa/model-registry.json"
for s in plain local daily quarantine vm; do printf 'exit 0\n' > "$CG/scripts/test-cg-$s.sh"; done
for s in local daily quarantine; do printf 'scripts/test-cg-%s.sh\t%s\tfixture\n' "$s" "$s"; done > "$CG/scripts/ci/suite-tiers.tsv"
printf "test('x', () => {});\n" > "$CG/scripts/cg.test.ts"
printf 'exit 0\n' > "$CG/scripts/trustlisted/a.sh"
printf 'exit 0\n' > "$CG/scripts/model/covered.sh"
git -C "$CG" add -A
git -C "$CG" commit -q -m "chore: base"
cg_base="$(git -C "$CG" rev-parse HEAD)"
git -C "$CG" update-ref refs/remotes/origin/main "$cg_base"
cg_change() {
    local f
    git -C "$CG" checkout -q -f "$cg_base" || return 1
    for f in "$@"; do printf '# changed\n' >> "$CG/$f" || return 1; done
    git -C "$CG" commit -q -a -m "fix: change"
}
cg_check() {
    local r="$1" s
    shift
    for s in "$@"; do printf 'SUITE %s = CI\n' "$s"; done > "$CG/.git/cg-verdicts"
    ( cd "$CG" && bash "$IS" --check "$r" --from-file "$CG/.git/cg-verdicts" --tests-github 2>&1 )
}
for s in plain local; do
    cg_change "scripts/test-cg-$s.sh"
    out="$(cg_check "$cg_base..HEAD" "scripts/test-cg-$s.sh")"; rc=$?
    case "$s" in plain) cg_row="WB a touched suite that GitHub runs is accepted" ;; *) cg_row="WB a touched suite of tier local is accepted" ;; esac
    if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 1 impacted, 0 without a verdict, 1 to CI' && ! grepq "$out" -F 'NOT ACCEPTED'; then pass "$cg_row"; else fail "$cg_row: rc=$rc out=$out"; fi
done
out="$( cd "$CG" && bash "$IS" --check "$cg_base..HEAD" --from-file "$CG/.git/cg-verdicts" 2>&1 )"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/test-cg-local.sh (the PR changed it'; then pass "WB the same without the option is refused as before"; else fail "WB without the option: rc=$rc out=$out"; fi
for s in daily quarantine; do
    cg_change "scripts/test-cg-$s.sh"
    out="$(cg_check "$cg_base..HEAD" "scripts/test-cg-$s.sh")"; rc=$?
    if [ "$rc" -eq 1 ] && grepq "$out" -F "CI NOT ACCEPTED scripts/test-cg-$s.sh (tier $s"; then pass "WB a suite of tier $s is refused and named"; else fail "WB tier $s: rc=$rc out=$out"; fi
done
cg_change scripts/test-cg-plain.sh scripts/test-cg-local.sh
: > "$CG/.git/cg-verdicts"
cg_rest() { ( cd "$CG" && bash "$IS" --check "$cg_base..HEAD" --from-file "$CG/.git/cg-verdicts" "$@" 2>&1 ); }
out="$(cg_rest --tests-github --ci-rest-into "$CG/.git/cg-judged")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 2 impacted, 0 without a verdict, 2 to CI' && [ "$(cat "$CG/.git/cg-judged")" = $'scripts/test-cg-local.sh\nscripts/test-cg-plain.sh' ]; then pass "OL1 the rest is ruled CI and the judged list is written"; else fail "OL1 rest to CI: rc=$rc out=$out"; fi
printf 'SUITE scripts/test-cg-local.sh = PASS\n' > "$CG/.git/cg-verdicts"
out="$(cg_rest --tests-github --ci-rest-into "$CG/.git/cg-judged")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 2 impacted, 0 without a verdict, 1 to CI'; then pass "OL2 a suite with a verdict keeps it"; else fail "OL2 mixed: rc=$rc out=$out"; fi
out="$(cg_rest --ci-rest-into "$CG/.git/cg-judged")"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F -- '--ci-rest-into requires --tests-github'; then pass "OL3 without --tests-github it is refused"; else fail "OL3 alone: rc=$rc out=$out"; fi
cg_change scripts/test-cg-daily.sh
: > "$CG/.git/cg-verdicts"
out="$(cg_rest --tests-github --ci-rest-into "$CG/.git/cg-judged")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/test-cg-daily.sh (tier daily'; then pass "OL4 a suite ruled CI this way is refused like a written one"; else fail "OL4 tier: rc=$rc out=$out"; fi
cg_change scripts/test-cg-daily.sh
: > "$CG/scripts/ci/suite-tiers.tsv"
git -C "$CG" commit -q -a -m "fix: the branch drops the tiers"
out="$(cg_check "$cg_base..HEAD" scripts/test-cg-daily.sh)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/test-cg-daily.sh (tier daily'; then pass "WB the branch drops a tier row: main's row counts"; else fail "WB tier of main: rc=$rc out=$out"; fi
cg_change scripts/test-cg-vm.sh
printf '#!/usr/bin/env bash\necho "scripts/test-cg-vm.sh: runs in PR CI (cap 60s)"\n' > "$CG/scripts/handover/suite-coverage.sh"
git -C "$CG" commit -q -a -m "fix: the branch answers for itself"
out="$(cg_check "$cg_base..HEAD" scripts/test-cg-vm.sh)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/test-cg-vm.sh (not run in CI (SKIP_LIST)'; then pass "WB a suite GitHub skips is refused, by main's answer and not the branch's"; else fail "WB coverage of main: rc=$rc out=$out"; fi
cg_change scripts/cg.test.ts
out="$(cg_check "$cg_base..HEAD" scripts/cg.test.ts)"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/cg.test.ts (CI has no runner for it'; then pass "WB a touched TypeScript suite with no runner at GitHub is refused"; else fail "WB no runner: rc=$rc out=$out"; fi
cg_change scripts/trustlisted/a.sh scripts/test-cg-plain.sh
out="$(cg_check "$cg_base..HEAD" scripts/test-cg-plain.sh)"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F scripts/trustlisted/a.sh; then pass "WB the option with a listed file is refused"; else fail "WB listed file: rc=$rc out=$out"; fi
cg_change scripts/model/covered.sh scripts/test-cg-plain.sh
out="$(cg_check "$cg_base..HEAD" scripts/test-cg-plain.sh)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "WB the option with a file a registered model covers leaves the changed suite to GitHub"; else fail "WB covered file: rc=$rc out=$out"; fi
cg_change scripts/trustlisted/a.sh
printf '# changed\n' >> "$CG/scripts/test-cg-plain.sh"
git -C "$CG" commit -q -a -m "fix: change the suite"
out="$(cg_check HEAD~1..HEAD scripts/test-cg-plain.sh)"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F 'merge-base'; then pass "WB the option with a range that starts after main is refused"; else fail "WB short range: rc=$rc out=$out"; fi
out="$( cd "$CG" && bash "$IS" --plan "$cg_base..HEAD" --tests-github 2>&1 )"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F -- '--tests-github requires --check'; then pass "WB the option outside --check is refused"; else fail "WB the option with --plan: rc=$rc out=$out"; fi
# shellcheck source=scripts/lib/signed-yes-fixture.sh
. "$REPO_ROOT/scripts/lib/signed-yes-fixture.sh"
git -C "$CG" remote add origin "$(git -C "$REPO_ROOT" remote get-url origin)"
cg_change scripts/trustlisted/a.sh scripts/test-cg-plain.sh
git -C "$CG" checkout -q -B topic
cg_head="$(git -C "$CG" rev-parse HEAD)"
if ! { sy_setup "$REPO_ROOT" "$CG" && sy_author; }; then fail "PI set-up: no judge's records"; fi
cg_record() { sy_x bash "$IS" --check "$cg_base..HEAD" --from-file "$CG/.git/cg-verdicts" --tests-github "$@" 2>&1; }
cg_rows() { jq -s --arg h "$cg_head" 'map(select(.kind == "impacted" and .head == $h and .unverdicted_n == 0)) | length' "$CG/.git/cr-critic-scores.jsonl"; }
printf 'SUITE scripts/test-cg-plain.sh = CI\n' > "$CG/.git/cg-verdicts"
out="$(cg_record --record --branch topic --head "$cg_head")"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F "scripts/trustlisted/a.sh is on main's ci-trust-paths.txt" && [ "$(cg_rows)" = 0 ]; then pass "PI2 a listed file without a judge's yes is refused, no row"; else fail "PI2 no yes: rc=$rc out=$out"; fi
sy_yes pi1 "$cg_head" topic - || fail "PI1 set-up: no signed yes"
out="$(cg_record --record --branch topic --head "$cg_head")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cg_rows)" = 1 ]; then pass "PI1 a listed file with the judge's yes for this branch and head is accepted and recorded"; else fail "PI1 with a yes: rc=$rc rows=$(cg_rows) out=$out"; fi
out="$(cg_record)"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F "scripts/trustlisted/a.sh is on main's ci-trust-paths.txt" && [ "$(cg_rows)" -le 1 ]; then pass "PI2 the same yes without --record is refused"; else fail "PI2 without --record: rc=$rc out=$out"; fi
sy_gone
rm -rf "$CG"

plan_cx() { ( cd "$CX" && bash "$IS" --plan "$crange" 2>&1 ); }
out="$(plan_cx)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'LOCAL scripts/test-cx-b.sh (changed: failing-first proof required)'; then pass "P1 a changed suite is planned LOCAL with the failing-first proof required"; else fail "P1 changed suite plan: rc=$rc out=$out"; fi
if grepq "$out" -F 'LOCAL scripts/test-cx-vm.sh (not run in CI (SKIP_LIST)' && grepq "$out" -Fx 'CI scripts/lib/cx.test.mjs'; then pass "P3 a suite CI cannot run is planned LOCAL with its named reason, the node suite CI"; else fail "P3 named reasons: out=$out"; fi
if grepq "$out" -F 'CI scripts/test-cx-a.sh' && grepq "$out" -F 'CI scripts/test-cx-c.sh' && grepq "$out" -F 'impacted-suites: plan 5 impacted, 2 local, 3 to CI'; then pass "P1b untouched PR-CI suites are planned CI (2 local, 3 to CI)"; else fail "P1b plan summary: out=$out"; fi
out="$( cd "$CX" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$crange" 2>&1 )"
if grepq "$out" -F 'impacted-suites: plan 5 impacted, 5 local, 0 to CI'; then pass "P4 HIMMEL_SUITES_LOCAL=1 plans every suite local"; else fail "P4 local flag plan: out=$out"; fi
CY="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY"' EXIT
(
    fixture_enter_git_init_dir "$CY" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$CY/scripts/ci" "$CY/scripts/handover" "$CY/scripts/lib"
cp "$REPO_ROOT/scripts/ci/run-shell-tests.sh" "$CY/scripts/ci/run-shell-tests.sh"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$CY/scripts/handover/suite-coverage.sh"
: > "$CY/scripts/ci/suite-tiers.tsv"
printf '# lib\n' > "$CY/scripts/lib/cy-lib.sh"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do printf 'bash "$d/lib/cy-lib.sh"\n' > "$CY/scripts/test-cy-$n.sh"; done
git -C "$CY" add -A
git -C "$CY" commit -q -m "chore: base"
printf '# changed\n' >> "$CY/scripts/lib/cy-lib.sh"
printf '# changed\n' >> "$CY/scripts/test-cy-1.sh"
git -C "$CY" add -A
git -C "$CY" commit -q -m "fix: lib and one suite"
yrange="$(git -C "$CY" rev-parse HEAD~1)..$(git -C "$CY" rev-parse HEAD)"
out="$( cd "$CY" && bash "$IS" --plan "$yrange" 2>&1 )"; rc=$?
n_local=$(grep -c '^LOCAL ' <<< "$out")
if [ "$rc" -eq 0 ] && [ "$n_local" -le 5 ] && [ "$n_local" -ge 1 ] && grepq "$out" -F 'impacted-suites: plan 14 impacted, 1 local, 13 to CI'; then pass "P2 a PR with 14 impacted suites plans 1 local and 13 to CI"; else fail "P2 many impacted: rc=$rc local=$n_local out=$out"; fi
( cd "$CY" && bash "$IS" --plan --check "$yrange" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "P5 --plan with --check is a usage error (rc 2)"; else fail "P5 --plan --check: rc=$rc"; fi

CJ="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ"' EXIT
(
    fixture_enter_git_init_dir "$CJ" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$CJ/scripts/jira/live" "$CJ/scripts/nojob"
printf '// jl\n' > "$CJ/scripts/jira/jl.ts"
printf '// lib\n' > "$CJ/scripts/foo-lib.mjs"
printf "import './jl.ts';\n" > "$CJ/scripts/jira/y.test.ts"
printf "import '../jl.ts';\n" > "$CJ/scripts/jira/live/jira-live.test.ts"
printf "import '../jl.ts';\n" > "$CJ/scripts/jira/live/teardown.test.ts"
printf "run('jl.ts');\n" > "$CJ/scripts/nojob/z.test.mjs"
printf "run('jl.ts');\n" > "$CJ/scripts/nojob/w.test.mjs"
printf "import '../foo-lib.mjs';\n" > "$CJ/scripts/jira/x.test.ts"
mkdir -p "$CJ/marketplace/plugins/luna-mcp/src" "$CJ/marketplace/plugins/luna-mcp/tests"
printf '// lm\n' > "$CJ/marketplace/plugins/luna-mcp/src/lm.ts"
printf "run('lm.ts');\nimport '../../../../scripts/foo-lib.mjs';\n" > "$CJ/marketplace/plugins/luna-mcp/tests/e.test.ts"
mkdir -p "$CJ/scripts/lib/tests"
printf '// sl\n' > "$CJ/scripts/sl-store.mjs"
printf "import '../../sl-store.mjs';\n" > "$CJ/scripts/lib/tests/s.test.mjs"
git -C "$CJ" add -A
git -C "$CJ" commit -q -m "chore: suites"
j_root="$(git -C "$CJ" rev-parse HEAD)"
mkdir -p "$CJ/scripts/ci" "$CJ/scripts/cr"
for f in scripts/ci/pr-plan.sh scripts/ci/pr-job-gates.txt scripts/ci/impacted-selection.sh scripts/ci/ci-trust-paths.txt scripts/cr/impacted-suites.sh scripts/cr/anchor-handoff.sh; do
    cp "$REPO_ROOT/$f" "$CJ/$f"
done
git -C "$CJ" add -A
git -C "$CJ" commit -q -m "chore: base with the planner"
j_base="$(git -C "$CJ" rev-parse HEAD)"
git -C "$CJ" update-ref refs/remotes/origin/main "$j_base"
git -C "$CJ" checkout -q -b off
printf '// changed\n' >> "$CJ/scripts/foo-lib.mjs"
git -C "$CJ" commit -q -am "fix: a root lib"
j_off="$(git -C "$CJ" rev-parse HEAD)"
git -C "$CJ" checkout -q -b noplan "$j_root"
printf '// changed\n' >> "$CJ/scripts/foo-lib.mjs"
git -C "$CJ" commit -q -am "fix: a root lib, before the planner"
j_np="$(git -C "$CJ" rev-parse HEAD)"
git -C "$CJ" checkout -q -b on "$j_base"
printf '// changed\n' >> "$CJ/scripts/jira/jl.ts"
printf '// changed\n' >> "$CJ/scripts/nojob/w.test.mjs"
git -C "$CJ" commit -q -am "fix: the jira lib and one nojob suite"
j_on="$(git -C "$CJ" rev-parse HEAD)"
git -C "$CJ" checkout -q -b sl "$j_base"
printf '// changed\n' >> "$CJ/scripts/sl-store.mjs"
git -C "$CJ" commit -q -am "fix: the lib a scripts/lib/tests suite imports"
j_rng_sl="${j_base}..$(git -C "$CJ" rev-parse HEAD)"
git -C "$CJ" checkout -q -b lon "$j_base"
printf '// changed\n' >> "$CJ/marketplace/plugins/luna-mcp/src/lm.ts"
git -C "$CJ" commit -q -am "fix: the luna-mcp lib"
j_lon="$(git -C "$CJ" rev-parse HEAD)"
j_rng_lon="${j_base}..${j_lon}"
j_rng_on="${j_base}..${j_on}"
j_rng_off="${j_base}..${j_off}"
j_rng_np="${j_root}..${j_np}"
cj_check() { local r="$1"; shift; ( cd "$CJ" && printf '%s\n' "$@" | bash "$IS" --check "$r" 2>&1 ); }
JY='SUITE scripts/jira/y.test.ts = PASS'
JZ='SUITE scripts/nojob/z.test.mjs = PASS'
JW='SUITE scripts/nojob/w.test.mjs = PASS'
JL='SUITE scripts/jira/live/jira-live.test.ts = PASS'
JT='SUITE scripts/jira/live/teardown.test.ts = PASS'
out="$( cd "$CJ" && bash scripts/ci/pr-plan.sh "$j_base" "$j_off" 2>&1 )"
if grepq "$out" -Fx 'mode=impacted' && grepq "$out" -Fx 'run_node_suites=false'; then pass "J-control pr-plan.sh prints run_node_suites=false for J3's diff"; else fail "J-control plan for J3's diff: out=$out"; fi
out="$(cj_check "$j_rng_on" 'SUITE scripts/jira/y.test.ts = CI' "$JZ" "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'impacted-suites: 5 impacted, 0 without a verdict, 1 to CI' && ! grepq "$out" -F 'NOT ACCEPTED'; then pass "J1b an unchanged vitest suite with the gate on given = CI is accepted"; else fail "J1b vitest gate on: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" 'SUITE scripts/nojob/z.test.mjs = CI' "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/nojob/z.test.mjs (CI has no runner for it'; then pass "J2 a suite --runner does not map given = CI is refused: no runner"; else fail "J2 no runner: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_off" 'SUITE scripts/jira/x.test.ts = CI')"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/jira/x.test.ts (the node_suites gate is off' && ! grepq "$out" -F 'NOT ACCEPTED marketplace/plugins/luna-mcp/tests/e.test.ts'; then pass "J3a vitest suite whose diff leaves node_suites off is refused"; else fail "J3 gate off: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_np" 'SUITE scripts/jira/x.test.ts = CI')"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/jira/x.test.ts (the node_suites gate is off' && ! grepq "$out" -F 'NOT ACCEPTED marketplace/plugins/luna-mcp/tests/e.test.ts'; then pass "J4a vitest suite with an unreadable plan is refused as gate off"; else fail "J4 unreadable plan: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" "$JZ" 'SUITE scripts/nojob/w.test.mjs = CI' "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/nojob/w.test.mjs (the PR changed it: a changed or added suite runs locally)' && ! grepq "$out" -F 'CI has no runner'; then pass "J5 a changed unmapped suite is refused as changed, not as no runner"; else fail "J5 changed first: rc=$rc out=$out"; fi
out="$( cd "$CJ" && printf '%s\n' 'SUITE scripts/jira/y.test.ts = CI' "$JZ" "$JW" "$JL" "$JT" | HIMMEL_SUITES_LOCAL=1 bash "$IS" --check "$j_rng_on" 2>&1 )"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/jira/y.test.ts (HIMMEL_SUITES_LOCAL=1'; then pass "J6 HIMMEL_SUITES_LOCAL=1 refuses a JS/TS = CI"; else fail "J6 local flag: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" "$JZ" "$JW" 'SUITE scripts/jira/live/jira-live.test.ts = CI' 'SUITE scripts/jira/live/teardown.test.ts = CI')"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/jira/live/jira-live.test.ts (CI skips it' && ! grepq "$out" -F 'NOT ACCEPTED scripts/jira/live/teardown.test.ts' && grepq "$out" -F '5 impacted, 1 without a verdict, 1 to CI'; then pass "J7 a CI-skips suite is refused and its directory neighbour accepted"; else fail "J7 CI skips: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_sl" 'SUITE scripts/lib/tests/s.test.mjs = CI')"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: CI NOT ACCEPTED scripts/lib/tests/s.test.mjs (CI runs it only inside its shell suite'; then pass "J7b a scripts/lib/tests suite given = CI is refused: CI writes no line for it"; else fail "J7b lib tests = CI: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_sl" 'SUITE scripts/lib/tests/s.test.mjs = PASS')"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F 'NOT ACCEPTED'; then pass "J7c a scripts/lib/tests suite given = PASS is accepted"; else fail "J7c lib tests = PASS: rc=$rc out=$out"; fi
out="$( cd "$CJ" && bash "$IS" --plan "$j_rng_sl" 2>&1 )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'LOCAL scripts/lib/tests/s.test.mjs (CI runs it only inside its shell suite'; then pass "J7d --plan routes a scripts/lib/tests suite LOCAL"; else fail "J7d lib tests plan: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" 'SUITE scripts/nojob/z.test.mjs = SKIP not exercised by this diff' "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: SKIP NOT ACCEPTED scripts/nojob/z.test.mjs (CI has no runner for it' && grepq "$out" -F 'MISSING VERDICT scripts/nojob/z.test.mjs'; then pass "J8 a bare SKIP on a suite CI has no runner for is refused and counts as no verdict"; else fail "J8 bare SKIP no runner: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_off" 'SUITE scripts/jira/x.test.ts = SKIP not exercised by this diff')"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'impacted-suites: SKIP NOT ACCEPTED scripts/jira/x.test.ts (the node_suites gate is off' && grepq "$out" -F 'MISSING VERDICT scripts/jira/x.test.ts' && ! grepq "$out" -F 'SKIP NOT ACCEPTED marketplace/plugins/luna-mcp/tests/e.test.ts'; then pass "J9a bare SKIP on a vitest suite whose node_suites gate is off is refused"; else fail "J9 bare SKIP gate off: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" 'SUITE scripts/jira/y.test.ts = SKIP not exercised by this diff' "$JZ" "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F 'SKIP NOT ACCEPTED'; then pass "J10 a bare SKIP on a vitest suite CI manifests with the gate on stays accepted"; else fail "J10 bare SKIP CI proves: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" 'SUITE scripts/nojob/z.test.mjs = SKIP ruled HIMMEL-x-roadmap-chief no runner anywhere' "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F 'SKIP NOT ACCEPTED'; then pass "J11 a chief-ruled SKIP on a suite CI has no runner for stays accepted"; else fail "J11 ruled SKIP no runner: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_on" "$JY" "$JZ" 'SUITE scripts/nojob/z.test.mjs = SKIP not exercised by this diff' "$JW" "$JL" "$JT")"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F 'SKIP NOT ACCEPTED'; then pass "J12 a PASS beside a bare SKIP on a suite CI has no runner for stays accepted"; else fail "J12 PASS beside bare SKIP: rc=$rc out=$out"; fi
LE='marketplace/plugins/luna-mcp/tests/e.test.ts'
out="$( cd "$CJ" && bash scripts/ci/pr-plan.sh "$j_base" "$j_lon" 2>&1 )"
out_p="$( cd "$CJ" && bash "$IS" --plan "$j_rng_lon" 2>&1 )"
if grepq "$out" -Fx 'run_node_suites=true' && grepq "$out_p" -F "$LE"; then pass "J-lon the luna-mcp lib diff turns node_suites on and reaches the luna-mcp suite"; else fail "J-lon: plan=$out impacted=$out_p"; fi
out="$(cj_check "$j_rng_lon" "SUITE $LE = CI")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F '1 to CI' && ! grepq "$out" -F 'NOT ACCEPTED'; then pass "J13 a luna-mcp suite with the node_suites gate on given = CI is accepted"; else fail "J13 luna-mcp = CI gate on: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_off" 'SUITE scripts/jira/x.test.ts = PASS' "SUITE $LE = CI")"; rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F "impacted-suites: CI NOT ACCEPTED $LE (the node_suites gate is off"; then pass "J14 a luna-mcp suite whose diff leaves node_suites off is refused as gate off"; else fail "J14 luna-mcp = CI gate off: rc=$rc out=$out"; fi
out="$(cj_check "$j_rng_lon" "SUITE $LE = SKIP not exercised by this diff")"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F 'SKIP NOT ACCEPTED'; then pass "J15 a bare SKIP on a luna-mcp suite with the gate on stays accepted"; else fail "J15 luna-mcp bare SKIP gate on: rc=$rc out=$out"; fi
out="$( cd "$CJ" && bash "$IS" --plan "$j_rng_on" 2>&1 )"
if grepq "$out" -Fx 'CI scripts/jira/y.test.ts' && grepq "$out" -Fx 'CI scripts/jira/live/teardown.test.ts' && grepq "$out" -F 'LOCAL scripts/nojob/z.test.mjs (CI has no runner for it' && grepq "$out" -F 'LOCAL scripts/jira/live/jira-live.test.ts (CI skips it' && grepq "$out" -F 'impacted-suites: plan 5 impacted, 3 local, 2 to CI'; then pass "P6 --plan: J1b and the J7 neighbour CI, J2 and J7 LOCAL with the --check reason"; else fail "P6 plan, gate on: out=$out"; fi
out="$( cd "$CJ" && bash "$IS" --plan "$j_rng_off" 2>&1 )"
out_np="$( cd "$CJ" && bash "$IS" --plan "$j_rng_np" 2>&1 )"
if grepq "$out" -F 'LOCAL scripts/jira/x.test.ts (the node_suites gate is off' && grepq "$out_np" -F 'LOCAL scripts/jira/x.test.ts (the node_suites gate is off'; then pass "P6 --plan: J3 and J4 LOCAL as gate off"; else fail "P6 plan, gate off / unreadable: off=$out np=$out_np"; fi
out="$( cd "$CJ" && bash "$IS" --plan "$j_rng_on" 2>&1 )"
out_l="$( cd "$CJ" && HIMMEL_SUITES_LOCAL=1 bash "$IS" --plan "$j_rng_on" 2>&1 )"
if grepq "$out" -Fx 'LOCAL scripts/nojob/w.test.mjs (changed: failing-first proof required)' && grepq "$out_l" -Fx 'LOCAL scripts/jira/y.test.ts (HIMMEL_SUITES_LOCAL=1: every impacted suite runs locally)'; then pass "P6 --plan keeps its own changed and HIMMEL_SUITES_LOCAL texts"; else fail "P6 plan J5/J6: out=$out local=$out_l"; fi

CL="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ" "$CL"' EXIT
(
    fixture_enter_git_init_dir "$CL" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$CL/scripts/lib"
for n in $(seq 1 400); do printf '# lib\n' > "$CL/scripts/lib/biglib-$n.sh"; done
for s in $(seq 1 900); do
    for l in $(seq 1 20); do printf 'x="$d/lib/biglib-%s.sh" # line %s of suite %s\n' $(( (s * 7 + l * 13) % 400 + 1 )) "$l" "$s"; done > "$CL/scripts/test-big-$s.sh"
done
git -C "$CL" add -A
git -C "$CL" commit -q -m "chore: base"
for n in $(seq 1 400); do printf '# changed\n' >> "$CL/scripts/lib/biglib-$n.sh"; done
git -C "$CL" add -A
git -C "$CL" commit -q -m "fix: every lib"
lrange="$(git -C "$CL" rev-parse HEAD~1)..$(git -C "$CL" rev-parse HEAD)"
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/timeout-bin.sh"
if [ -z "$_TIMEOUT_BIN" ]; then
    pass "L1 SKIP: no timeout binary to bound the read"
else
    l_start=$SECONDS
    l_bound=60
    [ "$(uname -s)" = Linux ] || l_bound=300
    out="$( cd "$CL" && "$_TIMEOUT_BIN" "$l_bound" bash "$IS" "$lrange" 2>/dev/null )"; rc=$?
    l_wall=$((SECONDS - l_start))
    l_want="$(for s in $(seq 1 900); do printf 'scripts/test-big-%s.sh\n' "$s"; done | LC_ALL=C sort)"
    l_got="$(env LC_ALL=C sort <<< "$out")"
    if [ "$rc" -eq 0 ] && [ "$l_got" = "$l_want" ]; then pass "L1 a 900-suite range is read in ${l_wall}s inside the ${l_bound} s bound, with exactly the 900 suite names"; else fail "L1 large range: rc=$rc suites=$(grep -c . <<< "$out") wall=${l_wall}s (rc 124 = over the ${l_bound} s bound; first line: $(head -n 1 <<< "$out"))"; fi
fi

TV="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ" "$CL" "$TV"' EXIT
(
    fixture_enter_git_init_dir "$TV" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
tv_mk() { mkdir -p "$TV/$(dirname "$1")"; printf '%s\n' "${2:-# $1}" > "$TV/$1"; }
TI_EC=scripts/observability/test-exit-codes.sh
TI_MC=scripts/handover/chief-kit/test-model-check-report.sh
TI_PS=scripts/lanes/tests/pstack-plugin.test.mjs
tv_mk "$TI_EC" '# fixture: names no scanned file'
tv_mk "$TI_MC" '# fixture: names no scanned file'
tv_mk "$TI_PS" '// fixture: names no scanned file'
tv_mk scripts/test-unrelated.sh '# fixture'
tv_mk scripts/cr/file-deferred-issues.sh
tv_mk scripts/observability/exit-codes.json '{}'
tv_mk marketplace/plugins/pstack/skills/statechart/scripts/test/render.test.ts
tv_mk marketplace/plugins/pstack/skills/statechart/scripts/new-file.ts
tv_mk scripts/unrelated/foo.sh
tv_mk docs/notes.md
TI_AS=scripts/ci/test-check-no-absent-search-tools.sh
tv_mk "$TI_AS" '# fixture: names no scanned file'
tv_mk .claude/agents/judge.md
tv_mk scripts/hooks/fixture-hook.sh
TI_WS=scripts/models/test-check-wording-sites.sh
tv_mk "$TI_WS"
tv_mk scripts/cr/critics.json
tv_mk scripts/handover/critics.json
TI_LP=scripts/lanes/test-lane-parity-check.sh
TI_LP_IN=".claude/settings.json marketplace/plugins/himmel-ops/hooks/hooks.json .codex/hooks.json .codex/hook-chains.conf .agents/hooks.json scripts/hooks/antigravity-hook-adapter.sh docs/internals/lane-parity.md"
mkdir -p "$TV/scripts/lanes"
cp "$REPO_ROOT/$TI_LP" "$TV/$TI_LP"
for f in $TI_LP_IN; do tv_mk "$f"; done
mkdir -p "$TV/scripts/ci"
[ ! -f "$TI_MANIFEST" ] || cp "$TI_MANIFEST" "$TV/scripts/ci/tree-invariant-suites.txt"
git -C "$TV" add -A
git -C "$TV" commit -q -m "chore: base"
tv_change() {
    printf '# changed\n' >> "$TV/$1" || return 1
    git -C "$TV" add -A || return 1
    git -C "$TV" commit -q -m "fix: change $1" || return 1
    tv_range="$(git -C "$TV" rev-parse HEAD~1)..$(git -C "$TV" rev-parse HEAD)"
}
tv_is() { ( cd "$TV" && bash "$IS" "$@" 2>/dev/null ); }

tv_change scripts/cr/file-deferred-issues.sh
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_EC" && ! grepq "$out" -Fx "$TI_MC" && ! grepq "$out" -Fx "$TI_PS"; then pass "TI1 a registered script changed selects test-exit-codes.sh and neither statechart suite"; else fail "TI1 registered script: $out"; fi
tv_change scripts/observability/exit-codes.json
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_EC"; then pass "TI2 a change to the registry itself selects test-exit-codes.sh"; else fail "TI2 registry: $out"; fi
tv_change marketplace/plugins/pstack/skills/statechart/scripts/test/render.test.ts
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_MC" && grepq "$out" -Fx "$TI_PS" && ! grepq "$out" -Fx "$TI_EC"; then pass "TI3 a file in the vendored statechart tree selects the model-check and pstack suites, not test-exit-codes.sh"; else fail "TI3 statechart tree: $out"; fi
tv_change marketplace/plugins/pstack/skills/statechart/scripts/new-file.ts
out="$(tv_is "$tv_range" --shell)"
if grepq "$out" -Fx "$TI_MC" && ! grepq "$out" -F 'pstack-plugin.test.mjs'; then pass "TI3b --shell keeps the manifest's shell suite and drops its mjs suite"; else fail "TI3b --shell: $out"; fi
printf '%s\n' scripts/cr/file-deferred-issues.sh marketplace/plugins/pstack/skills/statechart/scripts/new-file.ts scripts/unrelated/foo.sh > "$TV/ti-paths.txt"
out="$( cd "$TV" && bash "$IS" --paths-file "$TV/ti-paths.txt" "$tv_range" 2>/dev/null )"
if grepq "$out" -Fx "scripts/cr/file-deferred-issues.sh	$TI_EC" && grepq "$out" -Fx "marketplace/plugins/pstack/skills/statechart/scripts/new-file.ts	$TI_MC" && ! grepq "$out" -F "scripts/unrelated/foo.sh	scripts/"; then pass "TI4 --paths-file selects each path's manifest suite and nothing for an unrelated path"; else fail "TI4 --paths-file: $out"; fi
tv_change scripts/unrelated/foo.sh
out="$(tv_is "$tv_range")"
if ! grepq "$out" -Fx "$TI_EC" && ! grepq "$out" -Fx "$TI_MC" && ! grepq "$out" -Fx "$TI_PS"; then pass "TI5 negative control: a change outside every declared tree selects none of the three"; else fail "TI5 negative control: $out"; fi
tv_change docs/notes.md
out="$(tv_is "$tv_range")"
if ! grepq "$out" -Fx "$TI_EC" && ! grepq "$out" -Fx "$TI_MC"; then pass "TI6 a path outside the manifest's regexes adds no suite"; else fail "TI6 outside path: $out"; fi
tv_change .claude/agents/judge.md
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_AS"; then pass "TI6a an agent file changed selects test-check-no-absent-search-tools.sh"; else fail "TI6a agent file: $out"; fi
tv_change scripts/hooks/fixture-hook.sh
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_AS"; then pass "TI6b a hook script changed selects test-check-no-absent-search-tools.sh"; else fail "TI6b hook script: $out"; fi
tv_change scripts/unrelated/foo.sh
out="$(tv_is "$tv_range")"
if ! grepq "$out" -Fx "$TI_AS"; then pass "TI6c negative control: an unrelated file does not select test-check-no-absent-search-tools.sh"; else fail "TI6c unrelated path: $out"; fi
for f in scripts/handover/critics.json scripts/cr/critics.json; do
    tv_change "$f"
    out="$(tv_is "$tv_range")"
    if grepq "$out" -Fx "$TI_WS"; then pass "TI6f $f changed selects test-check-wording-sites.sh"; else fail "TI6f $f: $out"; fi
done
for f in $TI_LP_IN; do
    tv_change "$f"
    out="$(tv_is "$tv_range")"
    if grepq "$out" -Fx "$TI_LP"; then pass "TI6d $f changed selects the shipped test-lane-parity-check.sh, which checks the real tree"; else fail "TI6d $f: $out"; fi
done
tv_change scripts/unrelated/foo.sh
out="$(tv_is "$tv_range")"
if ! grepq "$out" -Fx "$TI_LP"; then pass "TI6e negative control: an unrelated file does not select test-lane-parity-check.sh"; else fail "TI6e unrelated path: $out"; fi
ti_re() { awk -F '\t' -v s="$1" '$1 == s { print $2 }' "$TI_MANIFEST" 2>/dev/null; }
ti_ec_re="$(ti_re "$TI_EC")"
ti_miss=""
ti_n=0
if [ -n "$ti_ec_re" ]; then
    for k in $(git -C "$REPO_ROOT" grep -h -E '^    "[^"]+": \{' HEAD -- scripts/observability/exit-codes.json | sed -E 's/^ *"([^"]+)".*/\1/'); do
        ti_n=$((ti_n + 1))
        grepq "$k" -E "$ti_ec_re" || ti_miss="$ti_miss $k"
    done
fi
if [ -n "$ti_ec_re" ] && [ "$ti_n" -gt 0 ] && [ -z "$ti_miss" ]; then pass "TI7 every script the exit-code registry names ($ti_n) matches the manifest's regex for test-exit-codes.sh"; else fail "TI7 registry keys outside the manifest regex (checked $ti_n):${ti_miss:- (no regex or no keys)}"; fi
ti_mc_re="$(ti_re "$TI_MC")"
ti_miss=""
ti_n=0
if [ -n "$ti_mc_re" ]; then
    for k in $(git -C "$REPO_ROOT" grep -l -e '' HEAD -- marketplace/plugins/pstack/skills/statechart/scripts | sed 's/^HEAD://'); do
        ti_n=$((ti_n + 1))
        grepq "$k" -E "$ti_mc_re" || ti_miss="$ti_miss $k"
    done
fi
if [ -n "$ti_mc_re" ] && [ "$ti_n" -gt 0 ] && [ -z "$ti_miss" ]; then pass "TI8 every vendored statechart file ($ti_n) matches the manifest's regex for test-model-check-report.sh"; else fail "TI8 vendored files outside the manifest regex (checked $ti_n):${ti_miss:- (no regex or no files)}"; fi
git -C "$TV" rm -q -f scripts/ci/tree-invariant-suites.txt
git -C "$TV" commit -q -m "chore: drop the manifest"
tv_change scripts/cr/file-deferred-issues.sh
out="$(tv_is "$tv_range")"
if grepq "$out" -Fx "$TI_EC"; then pass "TI9a a head that deleted the manifest still selects through the selector's own checkout"; else fail "TI9a head without manifest: $out"; fi
TC="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ" "$CL" "$TV" "$TC"' EXIT
mkdir -p "$TC/scripts/cr" "$TC/scripts/lib"
cp "$REPO_ROOT/scripts/cr/impacted-suites.sh" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$TC/scripts/cr/"
cp "$REPO_ROOT/scripts/lib/review-default-base.sh" "$TC/scripts/lib/"
out="$( cd "$TV" && bash "$TC/scripts/cr/impacted-suites.sh" "$tv_range" 2>&1 )"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" -F "$TI_EC" && ! grepq "$out" -i 'error\|impacted-suites:'; then pass "TI9b a manifest missing at the head and beside the selector selects nothing extra, prints no error and exits 0"; else fail "TI9b missing manifest: rc=$rc out=$out"; fi
mkdir -p "$TV/scripts/ci"
[ ! -f "$TI_MANIFEST" ] || cp "$TI_MANIFEST" "$TV/scripts/ci/tree-invariant-suites.txt"
git -C "$TV" add -A
git -C "$TV" commit -q -m "chore: restore the manifest"
tv_change scripts/cr/file-deferred-issues.sh
out="$( cd "$TV" && bash "$TC/scripts/cr/impacted-suites.sh" "$tv_range" 2>/dev/null )"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -Fx "$TI_EC"; then pass "TI9c a row only the head carries selects its suite when no manifest sits beside the selector"; else fail "TI9c head-only rows: rc=$rc out=$out"; fi
printf '%s\t%s\n' scripts/test-unrelated.sh '^(unclosed' >> "$TV/scripts/ci/tree-invariant-suites.txt"
mkdir -p "$TC/scripts/ci"
cp "$TV/scripts/ci/tree-invariant-suites.txt" "$TC/scripts/ci/tree-invariant-suites.txt"
git -C "$TV" add -A
git -C "$TV" commit -q -m "chore: add a malformed row"
tv_change scripts/cr/file-deferred-issues.sh
out="$( cd "$TV" && bash "$TC/scripts/cr/impacted-suites.sh" "$tv_range" 2>/dev/null )"; rc=$?
err="$( cd "$TV" && bash "$TC/scripts/cr/impacted-suites.sh" "$tv_range" 2>&1 >/dev/null )"; rc_err=$?
if [ "$rc" -eq 0 ] && [ "$rc_err" -eq 0 ] && grepq "$out" -Fx "$TI_EC" && ! grepq "$out" -Fx scripts/test-unrelated.sh && [ "$(grep -c -i 'malformed' <<< "$err")" -eq 1 ]; then pass "TI12 a malformed regex row prints one stderr warning, selects nothing, and leaves the other rows working"; else fail "TI12 malformed row: out=$out err=$err"; fi
if git -C "$REPO_ROOT" cat-file -e '247549974^{commit}' 2>/dev/null && git -C "$REPO_ROOT" cat-file -e '608952484^{commit}' 2>/dev/null; then
    out="$( cd "$REPO_ROOT" && bash "$IS" 247549974~1..247549974 2>/dev/null )"
    if grepq "$out" -Fx "$TI_EC"; then pass "TI10 the 247549974 range lists test-exit-codes.sh"; else fail "TI10 247549974: $out"; fi
    out="$( cd "$REPO_ROOT" && bash "$IS" 608952484~1..608952484 2>/dev/null )"
    if grepq "$out" -Fx "$TI_MC"; then pass "TI11 the 608952484 range lists test-model-check-report.sh"; else fail "TI11 608952484: $out"; fi
else
    pass "TI10 SKIP: 247549974 / 608952484 are not reachable in this clone"
fi


TG="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ" "$CL" "$TV" "$TC" "$TG"' EXIT
(
    fixture_enter_git_init_dir "$TG" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
tg_mk() { mkdir -p "$TG/$(dirname "$1")"; printf '%s\n' "${2:-# $1}" > "$TG/$1"; }
TG_SUITES="scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh"
for tg_s in $TG_SUITES; do tg_mk "$tg_s" '# fixture: names no hook'; done
tg_mk scripts/hooks/old-guard.sh
tg_mk scripts/unrelated/foo.sh
mkdir -p "$TG/scripts/ci"
[ ! -f "$TI_MANIFEST" ] || cp "$TI_MANIFEST" "$TG/scripts/ci/tree-invariant-suites.txt"
git -C "$TG" add -A
git -C "$TG" commit -q -m "chore: base"
tg_commit() {
    git -C "$TG" add -A || return 1
    git -C "$TG" commit -q -m "fix: $1" || return 1
    tg_range="$(git -C "$TG" rev-parse HEAD~1)..$(git -C "$TG" rev-parse HEAD)"
}
tg_is() { ( cd "$TG" && bash "$IS" "$@" 2>/dev/null ); }
tg_all() { for tg_s in $TG_SUITES; do grepq "$1" -Fx "$tg_s" || return 1; done; }
tg_none() { for tg_s in $TG_SUITES; do ! grepq "$1" -Fx "$tg_s" || return 1; done; }

tg_mk scripts/hooks/new-guard.sh
tg_commit "add a hook"
out="$(tg_is "$tg_range")"
if tg_all "$out"; then pass "TG1 adding a file under scripts/hooks/ selects bench-hook-stack and hook-jq"; else fail "TG1 add: $out"; fi
out="$(tg_is "$tg_range" --shell)"
if grepq "$out" -Fx scripts/hooks/test-hook-jq-no-user-library.sh && ! grepq "$out" -F bench-hook-stack.test.mjs; then pass "TG1b --shell keeps hook-jq and drops the mjs bench"; else fail "TG1b --shell: $out"; fi
printf '%s\n' scripts/hooks/another-new.sh scripts/unrelated/new.sh > "$TG/tg-paths.txt"
out="$( cd "$TG" && bash "$IS" --paths-file "$TG/tg-paths.txt" "$tg_range" 2>/dev/null )"
if grepq "$out" -Fx "scripts/hooks/another-new.sh	scripts/hooks/test-hook-jq-no-user-library.sh" && grepq "$out" -Fx "scripts/hooks/another-new.sh	scripts/hooks/bench-hook-stack.test.mjs" && ! grepq "$out" -F "scripts/unrelated/new.sh	scripts/"; then pass "TG1c --paths-file treats an absent scripts/hooks/ path as an add probe and selects the glob suites"; else fail "TG1c paths-file: $out"; fi
printf '# changed\n' >> "$TG/scripts/hooks/old-guard.sh"
tg_commit "modify a hook"
out="$(tg_is "$tg_range")"; tg_rc=$?
if [ "$tg_rc" -eq 0 ] && tg_none "$out"; then pass "TG2 only modifying an existing hook newly selects neither bench-hook-stack nor hook-jq (no widening past add/rename)"; else fail "TG2 modify: $out"; fi
git -C "$TG" mv scripts/hooks/old-guard.sh scripts/hooks/renamed-guard.sh
tg_commit "rename a hook"
out="$(tg_is "$tg_range")"
if tg_all "$out"; then pass "TG3 renaming a file under scripts/hooks/ selects bench-hook-stack and hook-jq"; else fail "TG3 rename: $out"; fi
tg_mk scripts/unrelated/new.sh
tg_commit "add outside hooks"
out="$(tg_is "$tg_range")"; tg_rc=$?
if [ "$tg_rc" -eq 0 ] && tg_none "$out"; then pass "TG4 adding a file outside scripts/hooks/ newly selects neither bench-hook-stack nor hook-jq"; else fail "TG4 outside add: $out"; fi
tg_mk scripts/hooks/sub/nested.sh
tg_commit "add a nested file"
out="$(tg_is "$tg_range")"; tg_rc=$?
if [ "$tg_rc" -eq 0 ] && tg_none "$out"; then pass "TG5 a file in a scripts/hooks/ subdirectory is not a hook and newly selects neither bench-hook-stack nor hook-jq"; else fail "TG5 nested add: $out"; fi
tg_mk scripts/test-tg-two.sh '# fixture: names nothing'
tg_mk scripts/test-tg-bad.sh '# fixture: names nothing'
printf 'scripts/test-tg-two.sh\t^scripts/unrelated/foo\\.sh$\n' >> "$TG/scripts/ci/tree-invariant-suites.txt"
printf 'scripts/test-tg-bad.sh\t^scripts/unrelated/foo\\.sh$\tsometimes\n' >> "$TG/scripts/ci/tree-invariant-suites.txt"
git -C "$TG" add -A
git -C "$TG" commit -q -m "chore: add a two-column row and a bad-mode row"
printf '# changed\n' >> "$TG/scripts/unrelated/foo.sh"
tg_commit "modify an unrelated file"
out="$(tg_is "$tg_range")"
err="$( cd "$TG" && bash "$IS" "$tg_range" 2>&1 >/dev/null )"
if grepq "$out" -Fx scripts/test-tg-two.sh && ! grepq "$out" -Fx scripts/test-tg-bad.sh && [ "$(grep -c -i 'malformed' <<< "$err")" -eq 1 ]; then pass "TG6 a two-column row still matches a modify, and an unknown third column is one malformed warning that selects nothing"; else fail "TG6 two-column/bad row: out=$out err=$err"; fi
LX="$(fixture_mktemp_dir)" || exit 1
LT="$(fixture_mktemp_dir)" || exit 1
LS="$(fixture_mktemp_dir)" || exit 1
rm -rf "$SHIM" "$SHIM2" "$SHD" "$BIG" "$SHIM3" "$SHIM4" "${SM:-}" "$CX" "$CY" "$CJ" "$CL" "$TG"
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS"' EXIT
(
    fixture_enter_git_init_dir "$LX" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
mkdir -p "$LX/scripts/lib" "$LX/docs"
printf 'v1\n' > "$LX/scripts/lib/lx-lib.sh"
printf '. scripts/lib/lx-lib.sh\n' > "$LX/scripts/test-lx-a.sh"
printf '. scripts/lib/lx-lib.sh\n' > "$LX/scripts/test-lx-b.sh"
printf 'doc\n' > "$LX/docs/lx.md"
git -C "$LX" add -A
git -C "$LX" commit -q -m "chore: base"
lx_base=$(git -C "$LX" rev-parse HEAD)
git -C "$LX" update-ref refs/remotes/origin/main "$lx_base"
git -C "$LX" checkout -q -b lx-docs
printf 'doc2\n' >> "$LX/docs/lx.md"
git -C "$LX" commit -q -am "docs: only a doc"
lx_docs=$(git -C "$LX" rev-parse HEAD)
git -C "$LX" checkout -q -b lx-lib "$lx_base"
printf 'v2\n' >> "$LX/scripts/lib/lx-lib.sh"
git -C "$LX" commit -q -am "fix: change the lib"
lx_head=$(git -C "$LX" rev-parse HEAD)
lx_range="$lx_base..$lx_head"
LXD="$LX/.git/impacted-lists"
LXL="$LX/.git/cr-critic-scores.jsonl"
LXV="$LS/verdicts.txt"
printf 'SUITE scripts/test-lx-a.sh = PASS\nSUITE scripts/test-lx-b.sh = PASS\n' > "$LXV"
: > "$LS/none.txt"
lx_rec() {
    local h="${1:-$lx_head}"
    lx_err=$( cd "$LX" && bash "$IS" --check "$lx_base..$h" --from-file "${2:-$LXV}" --record --branch feat/lx --head "$h" 2>&1 >/dev/null ); lx_rc=$?
}
lx_row() { tail -n 1 "$LXL" 2>/dev/null; }
lx_reset() { rm -rf "$LXD" "$LXL"; }
lx_blob() { git hash-object --no-filters -- "$1" 2>/dev/null; }
lx_fresh() { [ -n "$(find "$1" -prune -mtime -1 2>/dev/null)" ]; }
H40=0123456789abcdef0123456789abcdef01234567
H40B=fedcba9876543210fedcba9876543210fedcba98

( cd "$LX" && bash "$IS" "$lx_range" > "$LS/plain.txt" 2>/dev/null )
lx_id=$(lx_blob "$LS/plain.txt")
lx_mb=$(git -C "$LX" merge-base "$lx_base" "$lx_head")
lx_lister=$( cd "$LX" && bash "$IS" --lister-id 2>/dev/null )
lx_reset; lx_rec
lx_r=$(lx_row)
if [ "$lx_rc" -eq 0 ] && [ -s "$LS/plain.txt" ] && cmp -s "$LS/plain.txt" "$LXD/$lx_id.txt" \
    && [ "$(printf '%s' "$lx_r" | jq -r .suites_blob)" = "$lx_id" ] \
    && [ "$(printf '%s' "$lx_r" | jq -r .mb)" = "$lx_mb" ] \
    && [ -n "$lx_lister" ] && [ "$(printf '%s' "$lx_r" | jq -r .lister)" = "$lx_lister" ] \
    && [ "$(printf '%s' "$lx_r" | jq -r .impacted_n)" = 2 ]; then
    pass "IS1 --record writes the plain listing's bytes to impacted-lists/<blob>.txt and the row names the blob, the merge-base and the lister id"
else
    fail "IS1 recorded list: rc=$lx_rc row=$lx_r files=$(ls -A "$LXD" 2>&1) err=$lx_err"
fi
lx_reset; lx_rec "$lx_docs" "$LS/none.txt"; lx_rc1=$lx_rc
lx_rec "$lx_docs" "$LS/none.txt"
lx_e=e69de29bb2d1d6434b8b29ae775ad8c2e48c5391
if [ "$lx_rc1" -eq 0 ] && [ "$lx_rc" -eq 0 ] && [ -f "$LXD/$lx_e.txt" ] && [ ! -s "$LXD/$lx_e.txt" ] \
    && [ "$(find "$LXD" -mindepth 1 | wc -l | tr -d ' ')" = 1 ] \
    && [ "$(jq -r 'select(.kind == "impacted") | .suites_blob' "$LXL" | sort -u)" = "$lx_e" ] \
    && [ "$(lx_row | jq -r .impacted_n)" = 0 ]; then
    pass "IS1b an empty list is recorded as the empty blob, and a second record reuses that one file"
else
    fail "IS1b empty list: rc=$lx_rc1/$lx_rc files=$(ls -A "$LXD" 2>&1) rows=$(cat "$LXL" 2>&1)"
fi
mkdir -p "$LT/scripts/cr" "$LT/scripts/lib" "$LT/scripts/ci"
cp "$REPO_ROOT/scripts/cr/impacted-suites.sh" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$LT/scripts/cr/"
cp "$REPO_ROOT/scripts/lib/review-default-base.sh" "$LT/scripts/lib/"
cp "$REPO_ROOT/scripts/ci/tree-invariant-suites.txt" "$LT/scripts/ci/"
lt_id() { ( cd "$LX" && bash "$LT/scripts/cr/impacted-suites.sh" --lister-id 2>/dev/null ); }
lt1=$(lt_id)
printf '%s\t%s\n' scripts/test-lt.sh '^lt$' >> "$LT/scripts/ci/tree-invariant-suites.txt"
lt2=$(lt_id)
printf 'x\n' > "$LT/scripts/cr/unrelated.txt"
lt3=$(lt_id)
if LC_ALL=C expr "$lt1" : '[0-9a-f]\{40\}$' >/dev/null && [ "$lt1" != "$lt2" ] && [ "$lt2" = "$lt3" ]; then
    pass "IS2 --lister-id changes with tree-invariant-suites.txt beside the script, and not with an unrelated file"
else
    fail "IS2 lister id: $lt1 / $lt2 / $lt3"
fi
lt_out=$( cd "$LX" && bash "$IS" --lister-id 2>/dev/null ); lt_rc=$?
if [ "$lt_rc" -eq 0 ] && [ "$(printf '%s\n' "$lt_out" | wc -l | tr -d ' ')" = 1 ] && LC_ALL=C expr "$lt_out" : '[0-9a-f]\{40\}$' >/dev/null; then
    pass "IS4 --lister-id alone prints one hex line and exits 0"
else
    fail "IS4 --lister-id alone: rc=$lt_rc out=$lt_out"
fi
mv "$LT/scripts/lib/review-default-base.sh" "$LT/scripts/lib/review-default-base.sh.off"
lt_err=$( cd "$LX" && bash "$LT/scripts/cr/impacted-suites.sh" --lister-id 2>&1 >/dev/null ); lt_rc=$?
lt_out=$( cd "$LX" && bash "$LT/scripts/cr/impacted-suites.sh" --lister-id 2>/dev/null )
mv "$LT/scripts/lib/review-default-base.sh.off" "$LT/scripts/lib/review-default-base.sh"
if [ "$lt_rc" -eq 2 ] && [ -z "$lt_out" ] && grepq "$lt_err" -F 'review-default-base.sh'; then
    pass "IS4b a missing lister input exits 2 and names it"
else
    fail "IS4b missing lister input: rc=$lt_rc out=$lt_out err=$lt_err"
fi
printf 'scripts/test-lx-a.sh\n' > "$LS/red.txt"
printf 'scripts/lib/lx-lib.sh\n' > "$LS/paths.txt"
lx_combo_bad=""
lx_is4a() {
    ( cd "$LX" && bash "$IS" --lister-id "$@" > "$LS/is4a.out" 2> "$LS/is4a.err" ); lx_x=$?
    if [ "$lx_x" -ne 2 ] || [ -s "$LS/is4a.out" ] || ! grep -qF 'is its own mode' "$LS/is4a.err"; then lx_combo_bad="$lx_combo_bad [$* rc=$lx_x]"; fi
}
lx_is4a --check "$lx_range"
lx_is4a --plan "$lx_range"
lx_is4a --check "$lx_range" --record --branch b --head "$lx_head"
lx_is4a --shell "$lx_range"
lx_is4a --check "$lx_range" --from-file "$LXV"
lx_is4a --runner scripts/lanes/tests/plugins.test.mjs
lx_is4a --runner-check
lx_is4a --selector-miss "$lx_range" --red-file "$LS/red.txt"
lx_is4a --paths-file "$LS/paths.txt" "$lx_range"
lx_is4a --red-file "$LS/red.txt"
lx_is4a --run scripts/test-lx-a.sh
lx_is4a "$lx_range"
lx_is4a --lister-id
if [ -z "$lx_combo_bad" ]; then pass "IS4a --lister-id with any other flag or a range exits 2 with no id"; else fail "IS4a combinations:$lx_combo_bad"; fi
lx_reset
( cd "$LX" && bash "$IS" --check "$lx_range" --shell --from-file "$LXV" --record --branch feat/lx --head "$lx_head" >/dev/null 2>&1 )
if [ ! -e "$LXD" ] && [ "$(lx_row | jq -r 'has("suites_blob")')" = false ]; then pass "IS3 --shell --record writes no list file and no suites_blob"; else fail "IS3 --shell: $(lx_row) $(ls -A "$LXD" 2>&1)"; fi
lx_reset; lx_rec; lx_rc0=$lx_rc
lx_reset; mkdir -p "$LS/elsewhere"; ln -s "$LS/elsewhere" "$LXD"
lx_rec
lx_r=$(lx_row)
if [ "$lx_rc" -eq "$lx_rc0" ] && [ -z "$(ls -A "$LS/elsewhere")" ] && [ "$(printf '%s' "$lx_r" | jq -r 'has("suites_blob") or has("mb") or has("lister")')" = false ] \
    && [ "$(printf '%s' "$lx_r" | jq -c .local_pass)" = '["scripts/test-lx-a.sh","scripts/test-lx-b.sh"]' ] \
    && [ "$(printf '%s\n' "$lx_err" | grep -c 'impacted-lists')" = 1 ]; then
    pass "IS5a a symlinked impacted-lists: nothing written through it, the row has no list fields, one stderr line, the same rc"
else
    fail "IS5a symlinked dir: rc=$lx_rc/$lx_rc0 row=$lx_r err=$lx_err elsewhere=$(ls -A "$LS/elsewhere")"
fi
rm -f "$LXD"
lx_reset; printf 'keep\n' > "$LXD"
lx_rec
lx_r=$(lx_row)
if [ "$lx_rc" -eq "$lx_rc0" ] && [ -f "$LXD" ] && [ "$(cat "$LXD")" = keep ] && [ "$(printf '%s' "$lx_r" | jq -r 'has("suites_blob")')" = false ] \
    && [ "$(printf '%s\n' "$lx_err" | grep -c 'impacted-lists')" = 1 ]; then
    pass "IS5e a regular file at impacted-lists is unchanged and the row has no list fields"
else
    fail "IS5e file at the dir path: rc=$lx_rc row=$lx_r err=$lx_err"
fi
rm -f "$LXD"
lx_reset; lx_rec
lx_old 13 "$LXD/$lx_id.txt"; lx_rec
if [ "$lx_rc" -eq 0 ] && [ "$(lx_blob "$LXD/$lx_id.txt")" = "$lx_id" ] && lx_fresh "$LXD/$lx_id.txt"; then pass "IS5b(a) a 13-day-old list is reused and renewed"; else fail "IS5b(a) reuse: rc=$lx_rc $(ls -lA "$LXD" 2>&1)"; fi
chmod 444 "$LXD/$lx_id.txt"
if [ -z "$(find "$LXD/$lx_id.txt" -perm 444)" ]; then fail "IS5b(b) setup: the old list is not mode 444"; fi
lx_old 20 "$LXD/$lx_id.txt"; lx_rec
if [ "$lx_rc" -eq 0 ] && [ "$(lx_blob "$LXD/$lx_id.txt")" = "$lx_id" ] && lx_fresh "$LXD/$lx_id.txt" && [ -n "$(find "$LXD/$lx_id.txt" -perm 600)" ]; then pass "IS5b(b) a 20-day-old list is pruned and written again (a new file, not the read-only old one renewed)"; else fail "IS5b(b) prune then write: rc=$lx_rc $(ls -lA "$LXD" 2>&1)"; fi
lx_reset; mkdir -p "$LXD"
printf 'n\n' > "$LXD/notes.md"; printf 'n\n' > "$LXD/$H40.txt.bak"; printf 't\n' > "$LXD/.tmp-x"; printf 't\n' > "$LXD/.tmp-y"
lx_old 20 "$LXD/notes.md" "$LXD/$H40.txt.bak"; lx_old 3 "$LXD/.tmp-x"
lx_rec
if [ -f "$LXD/notes.md" ] && [ -f "$LXD/$H40.txt.bak" ]; then pass "IS5c an old file with neither name pattern survives the prune"; else fail "IS5c unrelated files: $(ls -A "$LXD")"; fi
if [ ! -e "$LXD/.tmp-x" ] && [ -f "$LXD/.tmp-y" ]; then pass "IS5g a 3-day-old temp file is pruned and one of today survives"; else fail "IS5g temp files: $(ls -A "$LXD" 2>&1)"; fi
lx_reset; mkdir -p "$LXD"; printf 'scripts/forged.sh\n' > "$LXD/$lx_id.txt"
lx_rec
if [ "$lx_rc" -eq 0 ] && cmp -s "$LS/plain.txt" "$LXD/$lx_id.txt"; then pass "IS5d a list file with other bytes is replaced by the right ones"; else fail "IS5d forged list: $(cat "$LXD/$lx_id.txt" 2>&1)"; fi
lx_reset; mkdir -p "$LXD/sub" "$LXD/$H40B.txt"; printf 'target\n' > "$LS/target.txt"
ln -s "$LS/target.txt" "$LXD/$H40.txt"; printf 'deep\n' > "$LXD/sub/$H40.txt"; printf 'old\n' > "$LXD/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.txt"
lx_old 20 "$LXD/$H40.txt" "$LXD/sub/$H40.txt" "$LXD/$H40B.txt" "$LS/target.txt" "$LXD/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.txt"
lx_rec
if [ -L "$LXD/$H40.txt" ] && [ "$(cat "$LS/target.txt")" = target ] && [ -f "$LXD/sub/$H40.txt" ] && [ -d "$LXD/$H40B.txt" ]; then
    pass "IS5f a symlink, a depth-2 file and a directory named as list files survive the prune"
else
    fail "IS5f: $(ls -lAR "$LXD" 2>&1)"
fi
if [ ! -e "$LXD/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.txt" ]; then pass "IS5f the prune ran: a 20-day-old list file beside them is gone"; else fail "IS5f the old list file survived"; fi
mkdir -p "$LS/shim-touch"
printf '%s\n' '#!/usr/bin/env bash' \
    'c=0; for a in "$@"; do [ "$a" = -c ] && c=1; done' \
    'if [ "$c" = 1 ]; then for a in "$@"; do case "$a" in */impacted-lists/*) rm -f -- "$a" ;; esac; done; fi' \
    "exec $(command -v touch) \"\$@\"" > "$LS/shim-touch/touch"
chmod +x "$LS/shim-touch/touch"
lx_reset; lx_rec
PATH="$LS/shim-touch:$PATH" lx_rec
lx_b=$(lx_row | jq -r .suites_blob)
if [ "$lx_rc" -eq 0 ] && [ "$lx_b" = "$lx_id" ] && [ "$(lx_blob "$LXD/$lx_b.txt")" = "$lx_id" ]; then
    pass "IS5h a reuse whose file a prune removed writes it again, so the row names a file that exists"
else
    fail "IS5h race: rc=$lx_rc blob=$lx_b files=$(ls -A "$LXD" 2>&1) err=$lx_err"
fi
lx_u=""
for lx_l in C.UTF-8 en_US.UTF-8; do
    if [ "$(LC_ALL="$lx_l" locale 2>/dev/null | sed -n 's/^LC_CTYPE=//p' | tr -d '"')" = "$lx_l" ]; then lx_u="$lx_l"; break; fi
done
if [ -z "$lx_u" ]; then
    fail "IS6 control: neither C.UTF-8 nor en_US.UTF-8 is reported as LC_CTYPE by locale on this host"
else
    { lx_i1=$( cd "$LX" && env LC_ALL=C bash "$IS" --lister-id ); } 2>/dev/null
    { lx_i2=$( cd "$LX" && env LC_ALL="$lx_u" bash "$IS" --lister-id ); } 2>/dev/null
    if [ -n "$lx_i1" ] && [ -n "$lx_i2" ] && [ "$lx_i1" != "$lx_i2" ]; then pass "IS6 --lister-id differs between LC_ALL=C and $lx_u"; else fail "IS6 lister id under C / $lx_u: $lx_i1 / $lx_i2"; fi
fi
mkdir -p "$LS/shim-locale-2nd" "$LS/shim-locale-fail"
printf '%s\n' '#!/usr/bin/env bash' \
    "n=\$(cat '$LS/locale-calls' 2>/dev/null || echo 0); n=\$((n + 1)); echo \"\$n\" > '$LS/locale-calls'" \
    'if [ "$n" -ge 2 ]; then printf "LC_CTYPE=\"is7_SECOND.UTF-8\"\nLC_COLLATE=\"is7_SECOND.UTF-8\"\n"; exit 0; fi' \
    "exec $(command -v locale) \"\$@\"" > "$LS/shim-locale-2nd/locale"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$LS/shim-locale-fail/locale"
chmod +x "$LS/shim-locale-2nd/locale" "$LS/shim-locale-fail/locale"
rm -f "$LS/locale-calls"
lx_reset; PATH="$LS/shim-locale-2nd:$PATH" lx_rec
lx_r=$(lx_row)
if [ "$lx_rc" -eq "$lx_rc0" ] && [ -n "$lx_r" ] && [ "$(printf '%s' "$lx_r" | jq -r 'has("suites_blob") or has("mb") or has("lister")')" = false ] \
    && [ "$(printf '%s\n' "$lx_err" | grep -c 'lister')" = 1 ] && [ "$(cat "$LS/locale-calls" 2>/dev/null)" = 2 ]; then
    pass "IS7 a lister change during the record: the row has no list fields, one stderr line, the same rc"
else
    fail "IS7 lister change: rc=$lx_rc calls=$(cat "$LS/locale-calls" 2>&1) row=$lx_r err=$lx_err"
fi
lx_reset; PATH="$LS/shim-locale-fail:$PATH" lx_rec
lx_r=$(lx_row)
if [ "$lx_rc" -eq "$lx_rc0" ] && [ "$(printf '%s' "$lx_r" | jq -r 'has("suites_blob")')" = false ] \
    && [ "$(printf '%s' "$lx_r" | jq -c .local_pass)" = '["scripts/test-lx-a.sh","scripts/test-lx-b.sh"]' ] \
    && [ "$(printf '%s\n' "$lx_err" | grep -c 'lister')" = 1 ]; then
    pass "IS8 a failed lister read: the row keeps its local_pass, has no list fields, one stderr line, the same rc"
else
    fail "IS8 lister failure: rc=$lx_rc row=$lx_r err=$lx_err"
fi
mkdir -p "$LS/ci/scripts/cr" "$LS/ci/scripts/ci"
cp "$REPO_ROOT/scripts/ci/impacted-selection.sh" "$REPO_ROOT/scripts/ci/ci-trust-paths.txt" "$REPO_ROOT/scripts/ci/tree-invariant-suites.txt" "$LS/ci/scripts/ci/"
cp "$REPO_ROOT/scripts/cr/impacted-suites.sh" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$LS/ci/scripts/cr/"
lx_full=$( cd "$LX" && bash "$IS" "$lx_range" 2>/dev/null; echo "rc=$?" )
lx_ci=$( cd "$LX" && bash "$LS/ci/scripts/cr/impacted-suites.sh" "$lx_range" 2>/dev/null; echo "rc=$?" )
lx_fsh=$( cd "$LX" && bash "$IS" "$lx_range" --shell 2>/dev/null; echo "rc=$?" )
lx_csh=$( cd "$LX" && bash "$LS/ci/scripts/cr/impacted-suites.sh" "$lx_range" --shell 2>/dev/null; echo "rc=$?" )
if [ "$lx_ci" = "$lx_full" ] && [ "$lx_csh" = "$lx_fsh" ] && grepq "$lx_full" -Fx 'rc=0' && grepq "$lx_full" -Fx scripts/test-lx-a.sh; then
    pass "IS9 a copy with no scripts/lib lists and --shell-lists exactly as the full tree"
else
    fail "IS9 CI shape: full=[$lx_full] ci=[$lx_ci] shell=[$lx_fsh]/[$lx_csh]"
fi

GD="$(fixture_mktemp_dir)" || exit 1
gd_git() { git -C "$GD" -c user.email=t@e -c user.name=t "$@"; }
gd_mk() { mkdir -p "$GD/$(dirname "$1")"; printf '%s\n' "$2" > "$GD/$1"; }
( fixture_enter_git_init_dir "$GD" && git init -q ) || exit 1
gd_mk scripts/tool.sh '# tool'
for gd_s in gone edited kept; do gd_mk "scripts/test-$gd_s.sh" "bash \"\$d/tool.sh\" $gd_s"; done
gd_git add -A
gd_git commit -q -m base
gd_base=$(gd_git rev-parse HEAD)
gd_git checkout -q -b work
gd_mk scripts/tool.sh '# tool 2'
gd_git commit -q -a -m tool
gd_mid=$(gd_git rev-parse HEAD)
gd_mk scripts/tool.sh '# tool 3'
gd_mk scripts/test-edited.sh 'bash "$d/tool.sh" again'
gd_mk scripts/test-added.sh 'bash "$d/tool.sh"'
gd_git add -A
gd_git commit -q -m suites
gd_head=$(gd_git rev-parse HEAD)
gd_git checkout -q -b main-side "$gd_base"
gd_git rm -q scripts/test-gone.sh scripts/test-edited.sh
gd_git commit -q -m delete
gd_main=$(gd_git rev-parse HEAD)
gd_git checkout -q work
gd_git update-ref refs/remotes/origin/main "$gd_main"
gd_all=$'scripts/test-added.sh\nscripts/test-edited.sh\nscripts/test-gone.sh\nscripts/test-kept.sh'
gd_less=$'scripts/test-added.sh\nscripts/test-edited.sh\nscripts/test-kept.sh'
gd_is() { ( cd "$GD" && bash "$IS" "$@" 2>"$GD/.git/err" ); }
out="$(gd_is "$gd_base..$gd_head")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$gd_less" ] && grep -qF 'left out scripts/test-gone.sh (deleted on origin/main' "$GD/.git/err"; then
    pass "GD1 a suite the default branch deleted is left out and named"
else
    fail "GD1 rc=$rc out=[$out] err=[$(cat "$GD/.git/err")]"
fi
if grepq "$out" -Fx scripts/test-edited.sh && ! grep -qF 'left out scripts/test-edited.sh' "$GD/.git/err"; then
    pass "GD2 a suite deleted there but changed by the range stays"
else
    fail "GD2 out=[$out]"
fi
out="$(gd_is "$gd_base..$gd_head" --shell)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$gd_all" ]; then pass "GD3 --shell, which CI selects from, keeps it"; else fail "GD3 rc=$rc out=[$out]"; fi
out="$(gd_is "$gd_mid..$gd_head")"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -Fx scripts/test-gone.sh; then pass "GD4 a range from another base keeps it"; else fail "GD4 rc=$rc out=[$out]"; fi
gd_git update-ref refs/remotes/origin/main "$gd_base"
out="$( cd "$GD" && HIMMEL_IMPACTED_MEMO=1 bash "$IS" "$gd_base..$gd_head" 2>/dev/null )" || out="rc=$?"
gd_git update-ref refs/remotes/origin/main "$gd_main"
gd_memo="$(ls -i "$GD/.git/impacted-memo" 2>/dev/null)"
out2="$( cd "$GD" && HIMMEL_IMPACTED_MEMO=1 bash "$IS" "$gd_base..$gd_head" 2>/dev/null )" || out2="rc=$?"
if [ "$out" = "$gd_all" ] && [ "$out2" = "$gd_less" ] && [ -n "$gd_memo" ] && [ "$(ls -i "$GD/.git/impacted-memo")" = "$gd_memo" ]; then
    pass "GD5 a list read from the memo follows the default branch"
else
    fail "GD5 before=[$out] after=[$out2] memo=[$gd_memo]"
fi
printf 'SUITE %s = PASS\n' scripts/test-added.sh scripts/test-edited.sh scripts/test-kept.sh > "$GD/.git/verdicts"
gd_is --check "$gd_base..$gd_head" --from-file "$GD/.git/verdicts" --record --branch work --head "$gd_head" >/dev/null; rc=$?
gd_blob=$(jq -r 'select(.kind=="impacted") | .suites_blob // empty' "$GD/.git/cr-critic-scores.jsonl" | tail -n 1)
out="$(cat "$GD/.git/impacted-lists/$gd_blob.txt" 2>/dev/null)"
if [ "$rc" -eq 0 ] && [ -n "$gd_blob" ] && [ "$out" = "$gd_less" ]; then
    pass "GD6 --check wants no verdict for it and --record keeps the list without it"
else
    fail "GD6 rc=$rc blob=$gd_blob list=[$out] err=[$(cat "$GD/.git/err")]"
fi
gd_git checkout -q main-side
gd_git mv scripts/test-kept.sh scripts/test-moved.sh
gd_git commit -q -m rename
gd_git update-ref refs/remotes/origin/main HEAD
gd_git checkout -q work
out="$(gd_is "$gd_base..$gd_head")"; rc=$?
gd_git update-ref refs/remotes/origin/main "$gd_main"
if [ "$rc" -eq 0 ] && [ "$out" = "$gd_less" ] && ! grep -qF 'left out scripts/test-kept.sh' "$GD/.git/err"; then
    pass "GD8 a suite the default branch renamed stays"
else
    fail "GD8 rc=$rc out=[$out] err=[$(cat "$GD/.git/err")]"
fi
gd_tree=$(gd_git rev-parse "$gd_main^{tree}")
rm -f "$GD/.git/objects/${gd_tree:0:2}/${gd_tree:2}"
out="$(gd_is "$gd_base..$gd_head")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$gd_all" ] && grep -qF 'cannot read origin/main' "$GD/.git/err"; then
    pass "GD7 a default branch that cannot be read keeps it"
else
    fail "GD7 rc=$rc out=[$out] err=[$(cat "$GD/.git/err")]"
fi
rm -rf "$GD"

fi

if _part b; then
echo "== fast-local classification =="
FLX="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX"' EXIT
(
    fixture_enter_git_init_dir "$FLX" || exit 1
    git init -q
    git config user.email fixture@example.test
    git config user.name Fixture
)
mkdir -p "$FLX/scripts/ci" "$FLX/scripts/cr" "$FLX/scripts/handover" "$FLX/scripts/lib"
cp "$REPO_ROOT/scripts/ci/impacted-selection.sh" "$FLX/scripts/ci/"
cp "$REPO_ROOT/scripts/lib/timeout-bin.sh" "$FLX/scripts/lib/"
cp "$IS" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$FLX/scripts/cr/"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$FLX/scripts/handover/"
awk '{print} $0 == "SKIP_LIST=\"" {print "scripts/test-fl-vm.sh"}' "$REPO_ROOT/scripts/ci/run-shell-tests.sh" > "$FLX/scripts/ci/run-shell-tests.sh"
printf '^fixture-trust/' > "$FLX/scripts/ci/ci-trust-paths.txt"
printf '^fixture-core/\n' > "$FLX/scripts/ci/ci-trust-paths-core.txt"
printf '^fixture-path/\n' > "$FLX/scripts/ci/core-paths.txt"
mkdir -p "$FLX/scripts/qa"
printf '{"models":[{"id":"m","synced":{"blobs":[{"path":"fixture-model/a.sh"}]}}]}\n' > "$FLX/scripts/qa/model-registry.json"
printf 'scripts/test-fl-invariant.sh\t^scripts/lib/fl-lib\\.sh$\n' > "$FLX/scripts/ci/tree-invariant-suites.txt"
printf 'before\n' > "$FLX/scripts/lib/fl-lib.sh"
for s in fast slow missing vm quarantine changed; do printf 'bash scripts/lib/fl-lib.sh\n' > "$FLX/scripts/test-fl-$s.sh"; done
printf 'exit 0\n' > "$FLX/scripts/test-fl-invariant.sh"
for s in fast vm quarantine changed invariant; do printf 'scripts/test-fl-%s.sh\t3\n' "$s"; done > "$FLX/scripts/ci/suite-durations.tsv"
printf 'scripts/test-fl-slow.sh\t16\n' >> "$FLX/scripts/ci/suite-durations.tsv"
printf 'scripts/test-fl-quarantine.sh\tquarantine\tfixture\n' > "$FLX/scripts/ci/suite-tiers.tsv"
git -C "$FLX" add -A
git -C "$FLX" commit -qm 'chore: fixture base'
fl_base=$(git -C "$FLX" rev-parse HEAD)
git -C "$FLX" update-ref refs/remotes/origin/main "$fl_base"
printf 'after\n' >> "$FLX/scripts/lib/fl-lib.sh"
printf 'exit 0\n' >> "$FLX/scripts/test-fl-changed.sh"
git -C "$FLX" commit -qam 'fix: change fixture'
fl_head=$(git -C "$FLX" rev-parse HEAD)
fl_plan() { (cd "$FLX" && bash "$IS" --plan "$1..HEAD" 2>&1); }
fl_expect() {
    if grepq "$out" -E "$2"; then pass "$1"; else fail "$1: $out"; fi
}
out=$(fl_plan "$fl_base")
fl_expect 'FL1a fast shell suite' '^LOCAL-FAST scripts/test-fl-fast\.sh '
fl_expect 'FL1b slow shell suite' '^CI scripts/test-fl-slow\.sh$'
fl_expect 'FL1c missing duration' '^CI scripts/test-fl-missing\.sh$'
fl_expect 'FL1d skipped suite' '^LOCAL scripts/test-fl-vm\.sh \(not run in CI \(SKIP_LIST\)'
fl_expect 'FL1e quarantine suite' '^LOCAL scripts/test-fl-quarantine\.sh \(not in PR CI for certain'
fl_expect 'FL1f changed suite' '^LOCAL scripts/test-fl-changed\.sh \(changed:'
fl_expect 'FL1h tree invariant' '^LOCAL-FAST scripts/test-fl-invariant\.sh '
fl_expect 'FL1j plan summary' '^impacted-suites: plan 7 impacted, 3 local, 4 to CI, 2 fast-local$'
for s in fast slow missing invariant changed; do printf 'SUITE scripts/test-fl-%s.sh = CI\n' "$s"; done > "$FLX/.git/wb-verdicts"
printf 'SUITE scripts/test-fl-%s.sh = PASS\n' vm quarantine >> "$FLX/.git/wb-verdicts"
out=$(cd "$FLX" && bash "$IS" --check "$fl_base..HEAD" --from-file "$FLX/.git/wb-verdicts" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'CI NOT ACCEPTED scripts/test-fl-fast.sh (fast-local: missing'; then pass 'WB control: a fast suite with no run here is refused without the option'; else fail "WB fast control rc=$rc out=$out"; fi
out=$(cd "$FLX" && bash "$IS" --check "$fl_base..HEAD" --from-file "$FLX/.git/wb-verdicts" --tests-github 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F '7 impacted, 0 without a verdict, 5 to CI' && ! grepq "$out" -F 'NOT ACCEPTED'; then pass 'WB a fast suite with no run here is accepted with the option'; else fail "WB fast suite rc=$rc out=$out"; fi
fl_bound=$(. "$REPO_ROOT/scripts/lib/timeout-bin.sh" && [ -n "${_TIMEOUT_BIN:-}" ] && printf '%s\n' "$_TIMEOUT_BIN") || exit 1
mkdir -p "$FLX/.git/timeoutbin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FLX/.git/timeoutbin/timeout"
chmod +x "$FLX/.git/timeoutbin/timeout"
ln -s "$fl_bound" "$FLX/.git/timeoutbin/gtimeout"
out=$(PATH="$FLX/.git/timeoutbin:$PATH" fl_plan "$fl_base")
fl_expect 'FL1 bounded classifier resolves gtimeout' '^LOCAL-FAST scripts/test-fl-fast\.sh '
rm "$FLX/.git/timeoutbin/gtimeout"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FLX/.git/timeoutbin/gtimeout"
chmod +x "$FLX/.git/timeoutbin/gtimeout"
out=$(PATH="$FLX/.git/timeoutbin:$PATH" fl_plan "$fl_base"); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'bounded classifier needs GNU timeout'; then pass 'FL1 no timeout fails closed'; else fail "FL1 missing timeout rc=$rc out=$out"; fi
printf 'scripts/test-fl-fast.sh\t999\n' > "$FLX/scripts/ci/suite-durations.tsv"
git -C "$FLX" commit -qam 'change working duration'
out=$(fl_plan "$fl_base")
fl_expect 'FL1g trusted duration' '^LOCAL-FAST scripts/test-fl-fast\.sh '
git -C "$FLX" reset -q --hard "$fl_head"
printf '#!/usr/bin/env bash\nfor s in "$@"; do printf "%%s: nightly only\\n" "$s"; done\n' > "$FLX/scripts/handover/suite-coverage.sh"
git -C "$FLX" commit -qam 'change working coverage'
out=$(fl_plan "$fl_base")
fl_expect 'FL1g2 base class retained despite head coverage' '2 fast-local$'
fl_expect 'FL1g2 head coverage requires local' '^LOCAL scripts/test-fl-fast\.sh \(nightly only\)'
git -C "$FLX" reset -q --hard "$fl_head"
awk '{print} $0 == "SKIP_LIST=\"" {print "scripts/test-fl-fast.sh"}' "$FLX/scripts/ci/run-shell-tests.sh" > "$FLX/runner.new"
mv "$FLX/runner.new" "$FLX/scripts/ci/run-shell-tests.sh"
git -C "$FLX" commit -qam 'drop fast suite from head CI'
out=$(fl_plan "$fl_base")
fl_expect 'FL1g3 head SKIP_LIST routes fast suite LOCAL' '^LOCAL scripts/test-fl-fast\.sh \(not run in CI \(SKIP_LIST\)'
if grepq "$out" '^LOCAL-FAST scripts/test-fl-fast\.sh '; then fail 'FL1g3 head CI skip must not plan fast CI routing'; else pass 'FL1g3 no duplicate fast row'; fi
FLV="$FLX/verdicts"
printf '%s\n' 'SUITE scripts/test-fl-fast.sh = CI' 'SUITE scripts/test-fl-slow.sh = CI' 'SUITE scripts/test-fl-missing.sh = CI' 'SUITE scripts/test-fl-quarantine.sh = CI' 'SUITE scripts/test-fl-invariant.sh = CI' 'SUITE scripts/test-fl-vm.sh = PASS' 'SUITE scripts/test-fl-changed.sh = PASS' > "$FLV"
out=$(cd "$FLX" && bash "$IS" --check "$fl_base..HEAD" --from-file "$FLV" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -E 'CI NOT ACCEPTED scripts/test-fl-fast.sh \((fast-local: missing|.*SKIP_LIST)' && grepq "$out" 'MISSING VERDICT scripts/test-fl-fast.sh'; then pass 'FL1g3 head CI skip refuses CI verdict'; else fail "FL1g3 head CI skip rc=$rc out=$out"; fi
sed 's/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=shadow/' "$IS" > "$FLX/scripts/cr/impacted-suites.sh" || exit 1
out=$(cd "$FLX" && bash "$FLX/scripts/cr/impacted-suites.sh" --check "$fl_base..HEAD" --from-file "$FLV" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" 'CI NOT ACCEPTED scripts/test-fl-fast.sh.*SKIP_LIST'; then pass 'FL1g3 head CI skip keeps its SKIP_LIST refusal'; else fail "FL1g3 SKIP_LIST refusal rc=$rc out=$out"; fi
rm -f "$FLV"
git -C "$FLX" reset -q --hard "$fl_base"
for s in impacted-selection suite-coverage; do
    case "$s" in impacted-selection) p=ci ;; *) p=handover ;; esac
    printf '#!/usr/bin/env bash\ntouch "%s"\nexit 1\n' "$FLX/sentinel" > "$FLX/scripts/$p/$s.sh"
done
git -C "$FLX" commit -qam 'untrusted fixture base'
fl_untrusted=$(git -C "$FLX" rev-parse HEAD)
git -C "$FLX" checkout -q "$fl_head" -- scripts/lib/fl-lib.sh
git -C "$FLX" commit -qm 'change fixture tool'
git -C "$FLX" checkout -q "$fl_base" -- scripts/handover/suite-coverage.sh
git -C "$FLX" commit -qm 'restore head coverage'
out=$(fl_plan "$fl_untrusted")
fl_expect 'FL1i3 plan untrusted base' 'FAST-LOCAL UNAVAILABLE \(untrusted-base-ref'
if grepq "$out" '^LOCAL-FAST '; then fail 'FL1i3 untrusted plan routed fast'; else pass 'FL1i3 untrusted plan has no fast row'; fi
FLV="$FLX/verdicts"
for s in fast slow missing vm quarantine changed invariant; do printf 'SUITE scripts/test-fl-%s.sh = PASS\n' "$s"; done > "$FLV"
out=$(cd "$FLX" && bash "$IS" --check "$fl_untrusted..HEAD" --from-file "$FLV" 2>&1)
fl_expect 'FL1i3 check untrusted base' 'FAST-LOCAL UNAVAILABLE \(untrusted-base-ref'
if [ ! -e "$FLX/sentinel" ] && ! grepq "$out" 'LOCAL-FAST'; then pass 'FL1i3 no untrusted classifier executes'; else fail 'FL1i3 untrusted classifier executed'; fi

echo "== fast-local narrowing =="
FLN="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX" "$FLN"' EXIT
(
    fixture_enter_git_init_dir "$FLN" || exit 1
    git init -q
    git config user.email fixture@example.test
    git config user.name Fixture
)
mkdir -p "$FLN/scripts/ci" "$FLN/scripts/cr" "$FLN/scripts/handover" "$FLN/scripts/lib"
cp "$REPO_ROOT/scripts/ci/impacted-selection.sh" "$FLN/scripts/ci/"
cp "$REPO_ROOT/scripts/lib/timeout-bin.sh" "$FLN/scripts/lib/"
cp "$IS" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$FLN/scripts/cr/"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$FLN/scripts/handover/"
awk '{print} $0 == "SKIP_LIST=\"" {print "scripts/test-fn-vm.sh"}' "$REPO_ROOT/scripts/ci/run-shell-tests.sh" > "$FLN/scripts/ci/run-shell-tests.sh"
printf '^fixture-trust/' > "$FLN/scripts/ci/ci-trust-paths.txt"
: > "$FLN/scripts/ci/tree-invariant-suites.txt"
printf 'before\n' > "$FLN/scripts/lib/fn-lib.sh"
for s in lib other changed vm; do printf 'bash scripts/lib/fn-lib.sh\n' > "$FLN/scripts/test-fn-$s.sh"; done
for s in lib other changed vm; do printf 'scripts/test-fn-%s.sh\t3\n' "$s"; done > "$FLN/scripts/ci/suite-durations.tsv"
: > "$FLN/scripts/ci/suite-tiers.tsv"
git -C "$FLN" add -A
git -C "$FLN" commit -qm 'chore: fixture base'
fn_base=$(git -C "$FLN" rev-parse HEAD)
git -C "$FLN" update-ref refs/remotes/origin/main "$fn_base"
printf 'after\n' >> "$FLN/scripts/lib/fn-lib.sh"
printf 'exit 0\n' >> "$FLN/scripts/test-fn-changed.sh"
git -C "$FLN" commit -qam 'fix: change fixture'
fn_plan() { (cd "$FLN" && env -u HIMMEL_FAST_LOCAL_CLOSURE "$@" bash "$IS" --plan "$fn_base..HEAD" 2>&1); }
out=$(fn_plan)
fl_expect 'FN1 untouched CI-eligible suite stays CI' '^CI scripts/test-fn-other\.sh$'
fl_expect 'FN2 sibling suite of an edited file stays LOCAL-FAST' '^LOCAL-FAST scripts/test-fn-lib\.sh '
fl_expect 'FN3 PR-changed suite stays LOCAL' '^LOCAL scripts/test-fn-changed\.sh \(changed:'
fl_expect 'FN4 CI-ineligible suite stays LOCAL' '^LOCAL scripts/test-fn-vm\.sh \(not run in CI'
fl_expect 'FN5 summary counts one fast-local suite' '1 fast-local$'
if grepq "$out" '^LOCAL-FAST scripts/test-fn-other\.sh'; then fail 'FN1b untouched suite leaked into LOCAL-FAST'; else pass 'FN1b no untouched LOCAL-FAST row'; fi
out=$(fn_plan HIMMEL_FAST_LOCAL_CLOSURE=1)
fl_expect 'FN6 HIMMEL_FAST_LOCAL_CLOSURE=1 restores the closure class' '^LOCAL-FAST scripts/test-fn-other\.sh '
out=$(fn_plan HIMMEL_SUITES_LOCAL=1)
fl_expect 'FN7 HIMMEL_SUITES_LOCAL=1 plans the untouched suite LOCAL' '^LOCAL scripts/test-fn-other\.sh \(HIMMEL_SUITES_LOCAL=1'

echo "== fast-local static floor =="
ff_floor=$(awk '$0 == "FAST_LOCAL_FLOOR=\"" || $0 == "FAST_LOCAL_ALWAYS=\"" {on=1; next} on && $0 == "\"" {on=0} on' "$IS")
ff_max=$(sed -n 's/^FAST_LOCAL_MAX_SECS=//p' "$IS")
ff_bad=""
ff_n=0
for s in $ff_floor; do
    ff_n=$((ff_n + 1))
    [ -f "$REPO_ROOT/$s" ] || ff_bad="$ff_bad $s:absent"
    awk -F '\t' -v s="$s" -v max="$ff_max" '$1 == s && $2 ~ /^[0-9]+([.][0-9]+)?$/ && $2 <= max {ok=1} END {exit !ok}' "$REPO_ROOT/scripts/ci/suite-durations.tsv" || ff_bad="$ff_bad $s:over-cap-or-unmeasured"
    awk -F '\t' -v s="$s" '$1 == s && ($2 == "quarantine" || $2 == "daily") {bad=1} END {exit bad}' "$REPO_ROOT/scripts/ci/suite-tiers.tsv" || ff_bad="$ff_bad $s:quarantine-or-daily"
    ff_cov=$(bash "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$s" 2>&1)
    grepq "$ff_cov" ': runs in PR CI' || ff_bad="$ff_bad $s:not-in-PR-CI"
done
if [ "$ff_n" -gt 0 ] && [ -z "$ff_bad" ]; then pass "FF1 all $ff_n floor suites exist, are under the cap and run in PR CI"; else fail "FF1 floor list (n=$ff_n):$ff_bad"; fi

FFL="$(fixture_mktemp_dir)" || exit 1
FFH="$(fixture_mktemp_dir)" || exit 1
FFH=$(cd "$FFH" && pwd -P) || exit 1
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX" "$FLN" "$FFL" "$FFH"' EXIT
(
    fixture_enter_git_init_dir "$FFL" || exit 1
    git init -q
    git config user.email fixture@example.test
    git config user.name Fixture
)
mkdir -p "$FFL/scripts/handover" "$FFL/scripts/parity" "$FFL/fixture-trust" "$FFL/plain" "$FFH/state"
cp -R "$REPO_ROOT/scripts/ci" "$REPO_ROOT/scripts/cr" "$REPO_ROOT/scripts/lib" "$FFL/scripts/"
cp "$IS" "$FFL/scripts/cr/impacted-suites.sh"
printf 'suite_sem_dir() { printf "%%s\\n" "%s"; }\n' "$FFH/sem" >> "$FFL/scripts/lib/suite-semaphore.sh"
cp "$REPO_ROOT/scripts/handover/suite-coverage.sh" "$FFL/scripts/handover/"
find "$FFL/scripts" -name 'test-*.sh' -exec rm -f {} +
printf '^fixture-trust/' > "$FFL/scripts/ci/ci-trust-paths.txt"
: > "$FFL/scripts/ci/tree-invariant-suites.txt"
printf '#!/usr/bin/env bash\n! grep -q VIOLATION fixture-trust/rule.txt\n' > "$FFL/scripts/parity/test-ws5-invariants.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FFL/scripts/test-ff-plain.sh"
printf 'scripts/parity/test-ws5-invariants.sh\t1\nscripts/test-ff-plain.sh\t1\n' > "$FFL/scripts/ci/suite-durations.tsv"
: > "$FFL/scripts/ci/suite-tiers.tsv"
printf 'ok\n' > "$FFL/fixture-trust/rule.txt"
printf 'ok\n' > "$FFL/plain/data.txt"
for d in templates marketplace packaging; do mkdir "$FFL/$d" && : > "$FFL/$d/.gitkeep"; done
git -C "$FFL" add -A
git -C "$FFL" commit -qm 'chore: fixture base'
ff_base=$(git -C "$FFL" rev-parse HEAD)
git -C "$FFL" update-ref refs/remotes/origin/main "$ff_base"
ff_change() {
    git -C "$FFL" reset -q --hard "$ff_base" || exit 1
    printf '%s\n' "$2" >> "$FFL/$1"
    git -C "$FFL" commit -qam "fix: $1" || exit 1
}
ff_is() {
    out=$(cd "$FFL" && env -u HIMMEL_FAST_LOCAL_CLOSURE HOME="$FFH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$FFH/ledger" bash "$FFL/scripts/cr/impacted-suites.sh" "$@" 2>&1)
    rc=$?
}
ff_change fixture-trust/rule.txt VIOLATION
ff_is --plan "$ff_base..HEAD"
fl_expect 'FF2 full selection plans the floor suite LOCAL-FAST' '^LOCAL-FAST scripts/parity/test-ws5-invariants\.sh '
if grepq "$out" '^LOCAL-FAST scripts/test-ff-plain\.sh'; then fail "FF2b non-floor suite joined the full-selection class: $out"; else pass 'FF2b non-floor suite stays out of the full-selection class'; fi
ff_is --fast-local "$ff_base..HEAD" --state-dir "$FFH/state" --lock-dir "$FFH/mutex"
if [ "$rc" -eq 1 ]; then pass 'FF3 planted invariant failure -> --fast-local rc 1'; else fail "FF3 planted failure rc=$rc out=$out"; fi
fl_expect 'FF3b the floor suite ran and is red' 'FAST-LOCAL SUMMARY: pass=0 fail=1 '
ff_is --fast-local-gate "$ff_base..HEAD" --gate-source anchor
if [ "$rc" -eq 1 ] && grepq "$out" '^verdict fail'; then pass 'FF3c red floor record -> --fast-local-gate rc 1'; else fail "FF3c gate on red record rc=$rc out=$out"; fi
ff_change fixture-trust/rule.txt fine
ff_is --fast-local "$ff_base..HEAD" --state-dir "$FFH/state" --lock-dir "$FFH/mutex"
if [ "$rc" -eq 0 ]; then pass 'FF4 clean trust-path diff -> rc 0'; else fail "FF4 clean diff rc=$rc out=$out"; fi
fl_expect 'FF4b the floor suite ran and passed' 'FAST-LOCAL SUMMARY: pass=1 fail=0 '
ff_is --fast-local-gate "$ff_base..HEAD" --gate-source anchor
if [ "$rc" -eq 0 ] && grepq "$out" '^verdict ok'; then pass 'FF4c green floor record -> --fast-local-gate rc 0'; else fail "FF4c gate on green record rc=$rc out=$out"; fi
ff_change plain/data.txt more
ff_is --plan "$ff_base..HEAD"
if [ "$rc" -eq 0 ] && ! grepq "$out" 'test-ws5-invariants'; then pass 'FF5 impacted selection does not run the floor'; else fail "FF5 floor leaked into an impacted selection: rc=$rc out=$out"; fi
git -C "$FFL" reset -q --hard "$ff_base" || exit 1
mkdir -p "$FFL/scripts/docs"
printf '#!/usr/bin/env bash\n! grep -q DRIFT plain/data.txt\n' > "$FFL/scripts/docs/test-workflow-page-drift.sh"
printf 'scripts/docs/test-workflow-page-drift.sh\t1\n' >> "$FFL/scripts/ci/suite-durations.tsv"
printf 'ok\n' > "$FFL/plain/other.txt"
git -C "$FFL" add -A
git -C "$FFL" commit -qm 'chore: always-list fixture base'
ff_base=$(git -C "$FFL" rev-parse HEAD)
git -C "$FFL" update-ref refs/remotes/origin/main "$ff_base"
ff_change plain/data.txt DRIFT
ff_is --plan "$ff_base..HEAD"
fl_expect 'FA1 an impacted selection plans a selected FAST_LOCAL_ALWAYS suite LOCAL-FAST' '^LOCAL-FAST scripts/docs/test-workflow-page-drift\.sh '
ff_is --fast-local "$ff_base..HEAD" --state-dir "$FFH/state" --lock-dir "$FFH/mutex"
if [ "$rc" -eq 1 ] && grepq "$out" 'FAST-LOCAL SUMMARY: pass=0 fail=1 '; then pass 'FA2 the planted drift is red in --fast-local, before push'; else fail "FA2 planted drift rc=$rc out=$out"; fi
ff_change plain/other.txt more
ff_is --plan "$ff_base..HEAD"
if [ "$rc" -eq 0 ] && ! grepq "$out" '^LOCAL-FAST ' && ! grepq "$out" 'scripts/docs/test-workflow-page-drift\.sh'; then pass 'FA3 a FAST_LOCAL_ALWAYS suite CI does not select stays out'; else fail "FA3 unselected always suite planned: rc=$rc out=$out"; fi
ff_contract="scripts/ci/test-check-manifest-coverage.sh scripts/ci/test-ci-main-cron.sh scripts/models/test-prompt-targets.sh"
mkdir -p "$FFL/scripts/models"
for s in $ff_contract; do
    printf '#!/usr/bin/env bash\n! grep -q CONTRACT-BREAK fixture-trust/rule.txt\n' > "$FFL/$s"
    awk -F '\t' -v s="$s" '$1 == s' "$REPO_ROOT/scripts/ci/suite-durations.tsv" >> "$FFL/scripts/ci/suite-durations.tsv"
done
git -C "$FFL" add -A
git -C "$FFL" commit -qm 'chore: contract-suite fixture base'
ff_base=$(git -C "$FFL" rev-parse HEAD)
git -C "$FFL" update-ref refs/remotes/origin/main "$ff_base"
ff_change fixture-trust/rule.txt fine
ff_is --plan "$ff_base..HEAD"
for s in $ff_contract; do
    fl_expect "FA4 full selection plans $s LOCAL-FAST on its committed ledger row" "^LOCAL-FAST ${s//./\\.} "
done
if [ "$rc" -eq 0 ] && ! grepq "$out" '^LOCAL-FAST scripts/test-ff-plain\.sh'; then pass 'FA4b an unlisted fast suite stays out'; else fail "FA4b unlisted suite joined the class: rc=$rc out=$out"; fi
ff_change fixture-trust/rule.txt CONTRACT-BREAK
ff_is --fast-local "$ff_base..HEAD" --state-dir "$FFH/state" --lock-dir "$FFH/mutex"
if [ "$rc" -eq 1 ] && grepq "$out" 'FAST-LOCAL SUMMARY: pass=2 fail=3 '; then pass 'FA5 a break the added contract suites check is red in --fast-local, before push'; else fail "FA5 planted contract break rc=$rc out=$out"; fi
rm -rf "$FFL" "$FFH"

echo "== fast-local runner and record =="
FLR="$(fixture_mktemp_dir)" || exit 1
FLH="$(fixture_mktemp_dir)" || exit 1
FLH=$(cd "$FLH" && pwd -P) || exit 1
FLA="$(fixture_mktemp_dir)" || exit 1
rm -rf "$FFL" "$FFH"
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX" "$FLN" "$FLR" "$FLH" "$FLA"' EXIT
(
    fixture_enter_git_init_dir "$FLR" || exit 1
    git init -q
    git config user.email fixture@example.test
    git config user.name Fixture
)
mkdir -p "$FLR/scripts/ci" "$FLR/scripts/handover" "$FLR/scripts/lib" "$FLA/scripts/cr" "$FLA/scripts/ci" "$FLA/scripts/lib" "$FLH/state"
sed 's/^FL_LOCK_WAIT=1800$/FL_LOCK_WAIT=2/' "$IS" > "$FLA/scripts/cr/impacted-suites.sh"
cp "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$FLA/scripts/cr/"
cp "$REPO_ROOT/scripts/cr/ledger-append.sh" "$FLA/scripts/cr/"
cp "$REPO_ROOT/scripts/lib/station-id.cjs" "$REPO_ROOT/scripts/lib/policy-home.cjs" "$FLA/scripts/lib/"
cp "$REPO_ROOT/scripts/lib/"{review-default-base,suite-semaphore,proc-tree,worktree-prune-scoped}.sh "$FLA/scripts/lib/"
sed -e 's/^suite_sem_acquire()/fl_fixture_sem_acquire()/' -e 's/^suite_sem_acquire_ranked()/fl_fixture_sem_acquire_ranked()/' "$REPO_ROOT/scripts/lib/suite-semaphore.sh" > "$FLA/scripts/lib/suite-semaphore.sh"
cat >> "$FLA/scripts/lib/suite-semaphore.sh" <<'EOS'
suite_sem_acquire() {
    printf 'acquire\n' >> "$FL_FIXTURE_RUNS.mutex"
    [ -z "${FL_FIXTURE_LOCK_WAIT_LOG:-}" ] || printf '%s\n' "${SUITE_LOCK_WAIT:-}" >> "$FL_FIXTURE_LOCK_WAIT_LOG"
    fl_fixture_sem_acquire "$@"
}
suite_sem_acquire_ranked() {
    printf 'acquire\n' >> "$FL_FIXTURE_RUNS.mutex"
    [ -z "${FL_FIXTURE_LOCK_WAIT_LOG:-}" ] || printf '%s\n' "${SUITE_LOCK_WAIT:-}" >> "$FL_FIXTURE_LOCK_WAIT_LOG"
    fl_fixture_sem_acquire_ranked "$@"
}
EOS
mkdir -p "$FLA/scripts/handover/chief-kit"
cp "$REPO_ROOT/scripts/handover/chief-kit/fill_order.py" "$FLA/scripts/handover/chief-kit/"
cat > "$FLH/holder.sh" <<'EOS'
#!/usr/bin/env bash
# usage: holder.sh <name> <rank> <lock dir> <ready file> <release file>   (env FLA)
# Takes the fast-local slot through the fixture anchor's real ranked entry and
# holds it until the release file appears; it never writes the run markers.
set -u
unset HIMMEL_SUITE_SLOT_HELD
# shellcheck disable=SC1091
. "$FLA/scripts/lib/suite-semaphore.sh"
export HIMMEL_SUITE_SEMAPHORE_DIR="$3" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=60 HIMMEL_SUITE_SLOT_POLL=1
fl_fixture_sem_acquire_ranked fixture-holder "holder $1" "$2" || exit 3
: > "$4"
i=0
while [ ! -e "$5" ] && [ "$i" -lt 1200 ]; do sleep 0.1; i=$((i + 1)); done
suite_sem_release
EOS
cp "$REPO_ROOT/scripts/ci/suite-ledger.sh" "$FLA/scripts/ci/"
printf '\n' > "$FLA/scripts/ci/tree-invariant-suites.txt"
FLI="$FLA/scripts/cr/impacted-suites.sh"
cp "$REPO_ROOT/scripts/lib/prim.sh" "$FLR/scripts/lib/"
cp "$REPO_ROOT/scripts/lib/timeout-bin.sh" "$FLR/scripts/lib/"
cp "$REPO_ROOT/scripts/ci/live-witness.sh" "$FLR/scripts/ci/"
printf '#!/usr/bin/env bash\nexit 99\n' > "$FLR/scripts/ci/home-canary.sh"
printf 'base\n' > "$FLR/scenario"
for s in a b c; do
    printf 'cat scenario\nexit 0\n' > "$FLR/scripts/test-fl-$s.sh"
    printf 'scripts/test-fl-%s.sh\t3\n' "$s"
done > "$FLR/scripts/ci/suite-durations.tsv"
: > "$FLR/scripts/ci/suite-tiers.tsv"
mkdir -p "$FLR/scripts/hooks"
printf 'fast_local_prepush_gate "$@"\n' > "$FLR/scripts/hooks/check-cr-before-push.sh"
printf '  - id: code-review-before-push\n' > "$FLR/.pre-commit-config.yaml"
cat > "$FLR/scripts/ci/impacted-selection.sh" <<'EOS'
#!/usr/bin/env bash
# 124 is what `timeout` reports for a selector that ran over the limit.
case "${FL_FIXTURE_SCENARIO:-}" in selector-slow) exit 124 ;; selector-fail) exit 1 ;; esac
if [ "${FL_FIXTURE_SCENARIO:-}" = full ]; then
    printf 'mode full\nreason selector-error\n'
else
    printf 'mode impacted\nreason fixture\n'
    for s in a b c; do
        if [ "${FL_FIXTURE_SCENARIO:-}" = gate-skew ] && [ "$s" = c ]; then continue; fi
        printf 'suite scripts/test-fl-%s.sh\n' "$s"
    done
fi
EOS
cat > "$FLR/scripts/handover/suite-coverage.sh" <<'EOS'
#!/usr/bin/env bash
[ "$1" != --runner ] || shift 4
[ -z "${FL_FIXTURE_CLASS_SENTINEL:-}" ] || printf 'classifier\n' >> "$FL_FIXTURE_CLASS_SENTINEL"
for s in "$@"; do printf '%s: runs in PR CI (cap 60s)\n' "$s"; done
EOS
cat > "$FLR/scripts/ci/run-shell-tests.sh" <<'EOS'
#!/usr/bin/env bash
readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=2
set -uo pipefail
if [ "$1" = --list ]; then
    for s in a b c; do printf '[RUN ] scripts/test-fl-%s.sh\n' "$s"; done
    exit 0
fi
[ "$#" -eq 3 ] && [ "$1" = --only-list ] && [ "$3" = . ] || exit 6
fixture_common=$(git rev-parse --git-common-dir) || exit 2
fixture_common=$(cd "$fixture_common" && pwd -P) || exit 2
phase_dir=$(cd "$(dirname "$SUITE_MANIFEST")" && pwd -P) || exit 2
case "$phase_dir" in "$fixture_common/fast-local/"*/P1|"$fixture_common/fast-local/"*/P2|"$fixture_common/fast-local/"*/P3) ;; *) exit 2 ;; esac
[ "$2" = "$phase_dir/list" ] && [ "$SUITE_MANIFEST" = "$phase_dir/manifest" ] && [ "$FAIL_LOG_DIR" = "$phase_dir/fail-logs" ] || exit 2
[ -f "$phase_dir/list" ] && [ -r "$phase_dir/list" ] && [ ! -L "$phase_dir/list" ] || exit 2
phase="${phase_dir##*/}"
scenario="$FL_FIXTURE_SCENARIO"
printf '%s\t%s\t%s\n' "$phase" "$SUITE_JOBS" "$HOME" >> "$FL_FIXTURE_RUNS"
printf '%s %s\n' "$phase" "$(git rev-parse HEAD)" >> "$FL_FIXTURE_RUNS.heads"
for var in SUITE_STOP_ON_FAIL SUITE_IMPACTED_FROM_BASE SUITE_TIER_MODE SUITE_CHANGED_SINCE HIMMEL_SUITE_SEMAPHORE_DIR RST_SENTINEL_DIR HIMMEL_SUITE_LEDGER; do
    [ -z "${!var+x}" ] || exit 2
done
[ "${SUITE_LOCK_DIR:-}" = "$phase_dir/scan-root.lock" ] || exit 2
printf '%s\t%s\n' "$phase" "$SUITE_LOCK_DIR" >> "$FL_FIXTURE_RUNS.lockdirs"
printf '%s\n' "${SUITE_LOCK_WAIT:-}" >> "$FL_FIXTURE_RUNS.innerwait"
if [ -n "${FL_FIXTURE_PAR_DIR:-}" ] && [ "$phase" = P1 ]; then
    : > "$FL_FIXTURE_PAR_DIR/in.$$"
    for (( i=0; i<50; i++ )); do
        [ "$(ls "$FL_FIXTURE_PAR_DIR" | grep -c '^in\.')" -ge 2 ] && break
        sleep .1
    done
    printf '%s\n' "$(ls "$FL_FIXTURE_PAR_DIR" | grep -c '^in\.')" >> "$FL_FIXTURE_PAR_DIR/seen"
    sleep .5
    rm -f "$FL_FIXTURE_PAR_DIR/in.$$"
fi
if [ "$scenario" = interrupt-late ]; then
    trap 'trap "" TERM; sleep 60 & late=$!; printf "%s\n" "$late" > "$FL_FIXTURE_RUNS.late-child"; wait "$late"' TERM
fi
if [ "$scenario" = interrupt ] || [ "$scenario" = interrupt-late ]; then
    if [ "$scenario" = interrupt-late ]; then
        (trap '' TERM; : > "$FL_FIXTURE_RUNS.wait-ready"; exec sleep 60) &
    else
        sleep 20 &
    fi
    child=$!
    if [ "$scenario" = interrupt-late ]; then
        for (( i=0; i<50; i++ )); do
            if [ -e "$FL_FIXTURE_RUNS.wait-ready" ]; then break; fi
            sleep .1
        done
        [ -e "$FL_FIXTURE_RUNS.wait-ready" ] || exit 2
    fi
    printf '%s\n' "$child" > "$FL_FIXTURE_RUNS.child"
    : > "$FL_FIXTURE_RUNS.started"
    wait "$child"
fi
if [ "$scenario" = race ] && [ "$phase" = P1 ]; then
    : > "$FL_FIXTURE_RUNS.started"
    sleep .5
fi
case "$scenario" in
    runner2|runner6|runner124) echo 'live-witness: on, 0 suites watched, 0 hard, 0 warn'; exit "${scenario#runner}" ;;
    slots5) exit 5 ;;
    slots75) exit 75 ;;
    slots75-token) cat "$HOME/.env"; exit 75 ;;
    slots75-read) touch -a "$HOME/.env"; exit 75 ;;
    slots75-gone) rm -f "$HOME/.env"; exit 75 ;;
    slots75-acct) mkdir -p "$LIVE_WITNESS_ACCOUNT_HOME/.himmel"; exit 75 ;;
    token) cat "$HOME/.env" ;;
    read) touch -a "$HOME/.env" ;;
    dirty) printf 'changed\n' >> scenario ;;
    untracked) touch throwaway ;;
esac
printf 'mode full\nreason fixture\n' > "$SUITE_MANIFEST"
rc=0
while IFS= read -r s; do
    n="${s##*/}"
    fate='ran 0'
    case "$scenario:$phase:$n" in
        reds:P1:test-fl-a.sh|reds:P1:test-fl-b.sh|reds:P2:test-fl-a.sh|reds:P2:test-fl-b.sh|parallel:P1:test-fl-a.sh) fate='ran 1' ;;
        three-reds:P1:*|three-reds:P2:*) fate='ran 1' ;;
        p3-invalid:P1:test-fl-a.sh|p3-invalid:P2:test-fl-a.sh|p3-invalid:P3:test-fl-a.sh) fate='ran 1' ;;
        compare:P1:*|compare:P2:*|compare:P3:test-fl-a.sh|compare:P3:test-fl-b.sh) fate='ran 1' ;;
        compare-brackets:P1:test-fl-a.sh|compare-brackets:P2:test-fl-a.sh|compare-brackets:P3:test-fl-a.sh|compare-duration:P1:test-fl-a.sh|compare-duration:P2:test-fl-a.sh|compare-duration:P3:test-fl-a.sh|missing-log:P1:test-fl-a.sh|missing-log:P2:test-fl-a.sh|missing-log:P3:test-fl-a.sh) fate='ran 1' ;;
        missing-base:P1:test-fl-a.sh|missing-base:P2:test-fl-a.sh) fate='ran 1' ;;
        capkill:*:test-fl-a.sh|capkill-assert:P1:test-fl-a.sh|capkill-assert:P2:test-fl-a.sh) fate='ran 124' ;;
        capkill-nomark:P[12]:test-fl-a.sh|capkill-similar:P[12]:test-fl-a.sh|capkill-first:P[12]:test-fl-a.sh|capkill-live:P[12]:test-fl-a.sh|capkill-p2:P2:test-fl-a.sh) fate='ran 124' ;;
        capkill-abort:P[12]:test-fl-a.sh|capkill-abort-nofirst:P[12]:test-fl-a.sh|capkill-both:P[12]:test-fl-a.sh|capkill-nofirst:P[12]:test-fl-a.sh|capkill-firstdir:P[12]:test-fl-a.sh) fate='ran 124' ;;
        capkill-p2:P1:test-fl-a.sh) fate='ran 1' ;;
        flake:P1:test-fl-a.sh)
            fate='ran 1'
            printf '{"suite":"%s"}\n' "$s" > "$FAIL_LOG_DIR/flake-ledger.jsonl"
            printf '[FLAKE] %s (first run rc=1, passed on retry, 1s)\n' "$s" ;;
        cap:P1:test-fl-a.sh|cap-log:P1:test-fl-a.sh)
            printf 'CAP-ALERT %s (ran 4s, cap 2s, rc=124)\n' "$s"
            if [ "$scenario" = cap ]; then printf 'CAP-ALERT %s (ran 4s)\n' "$s" > "$FAIL_LOG_DIR/cap-alerts.txt"; fi ;;
        cap-prefix:P1:test-fl-a.sh) printf 'CAP-ALERT ./%s (ran 4s, cap 2s, rc=124)\n' "$s" ;;
        flake-ledger:P1:test-fl-a.sh) printf '{"suite":"./%s"}\n' "$s" > "$FAIL_LOG_DIR/flake-ledger.jsonl" ;;
        malformed-flake:P1:test-fl-a.sh) printf '{broken\n' > "$FAIL_LOG_DIR/flake-ledger.jsonl" ;;
        complete-unrun:P1:test-fl-a.sh) fate=unrun ;;
        budget:P1:test-fl-b.sh|budget:P1:test-fl-c.sh) fate=unrun ;;
        retry-unrun:P1:*) fate=unrun ;;
        budget-missing:P1:test-fl-b.sh) continue ;;
        skip:P1:test-fl-a.sh) fate=skip ;;
        all-skip:P1:*) fate=skip ;;
    esac
    if [ "$fate" = 'ran 1' ]; then
        rc=1
        message='FAIL expected 3 got 4'
        if [ "$scenario" = compare ] && [ "$phase" = P3 ] && [ "$n" = test-fl-b.sh ]; then message='FAIL expected 3 got 5'; fi
        if [ "$scenario" = compare-brackets ]; then
            message='FAIL expected [3] got [4]'
            [ "$phase" != P3 ] || message='FAIL expected [3] got [5]'
        fi
        if [ "$scenario" = compare-duration ]; then
            message='FAIL expected 4s got 5s'
            [ "$phase" != P3 ] || message='FAIL expected 4s got 6s'
        fi
        if [ "$scenario" = missing-log ]; then
            printf '%s\n' "$message"
        else
            printf '%s pid=%s tmp.ABCDEF %s 4s\n' "$message" "$$" "$PWD" > "$FAIL_LOG_DIR/$(printf '%s' "$s" | sed 's/_/_u/g; s#/#_s#g').log"
        fi
    fi
    if [ "$fate" = 'ran 124' ]; then
        rc=1
        capped_name="$s"
        [ "$scenario" != capkill-similar ] || capped_name="${s%a.sh}aa.sh"
        [ "$scenario" = capkill-nomark ] || printf '[CAP EXCEEDED] %s (ran 4s, cap 2s) — killed by the runner'"'"'s watchdog at the cap, no exit status observed\n' "$capped_name"
        message='ok 1 still running'
        [ "$scenario" != capkill-assert ] || message='FAIL expected 3 got 4'
        [ "$scenario" != capkill-live ] || message=$(printf 'ok 1 still running\n[LIVE-STATE] sentinel changed')
        safe_name=$(printf '%s' "$s" | sed 's/_/_u/g; s#/#_s#g')
        printf '%s\n' "$message" > "$FAIL_LOG_DIR/$safe_name.log"
        case "$scenario" in
            capkill-first|capkill-both|capkill-nofirst|capkill-firstdir) printf '[RETRY] %s exceeded its 2s cap; re-running it once\n' "$s" ;;
            capkill-abort|capkill-abort-nofirst) printf '[RETRY] %s failed (rc=1); re-running it once\n' "$s" ;;
        esac
        case "$scenario" in
            capkill-first) printf 'not ok 1 - real assertion\n' > "$FAIL_LOG_DIR/$safe_name.first.log" ;;
            capkill-both) printf 'ok 1 still running\n' > "$FAIL_LOG_DIR/$safe_name.first.log" ;;
            capkill-abort) printf 'ok 1 - setup\n' > "$FAIL_LOG_DIR/$safe_name.first.log" ;;
            capkill-firstdir) mkdir "$FAIL_LOG_DIR/$safe_name.first.log" ;;
        esac
    fi
    printf '%s %s\n' "$fate" "$s" >> "$SUITE_MANIFEST"
    printf '%s %s\n' "$phase" "$s" >> "$FL_FIXTURE_RUNS.suites"
done < "$phase_dir/list"
if [ "$scenario" = budget ] || [ "$scenario" = budget-missing ] || [ "$scenario" = retry-unrun ]; then
    printf 'ERROR: run budget of 600s expired — these suites never ran:\n'
    rc=1
else
    : > "$FAIL_LOG_DIR/.run-complete"
fi
case "$scenario" in runner1-clean|all-skip) rc=1 ;; esac
if [ "$scenario" = changed-phase-list ]; then
    rm -f "$2"
    ln -s "$FL_FIXTURE_RUNS.suites" "$2" || exit 2
fi
case "$scenario" in
    phase-header-link|phase-rows-link)
        printf 'unchanged\n' > "$FL_FIXTURE_RUNS.protected"
        name="${scenario#phase-}"; name="${name%-link}"
        ln -s "$FL_FIXTURE_RUNS.protected" "$phase_dir/$name" || exit 2 ;;
esac
if [ "$scenario" != witness ] && [ "$scenario:$phase" != p3-invalid:P3 ]; then echo 'live-witness: on, 3 suites watched, 0 hard, 0 warn'; fi
exit "$rc"
EOS
git -C "$FLR" add -A
git -C "$FLR" commit -qm 'chore: fixture runner base'
flr_base=$(git -C "$FLR" rev-parse HEAD)
git -C "$FLR" update-ref refs/remotes/origin/main "$flr_base"
flr_case() {
    case "$1" in ''|*[!A-Za-z0-9_-]*) return 2 ;; esac
    git -C "$FLR" reset -q --hard "$flr_base" || exit 1
    rm -f "$FLR/throwaway"
    cp "$REPO_ROOT/scripts/ci/home-canary.sh" "$FLR/scripts/ci/"
    printf '%s\n' "$1" > "$FLR/scenario"
    git -C "$FLR" commit -qam "fixture $1" || exit 1
    flr_head=$(git -C "$FLR" rev-parse HEAD)
    flr_rec="$FLR/.git/fast-local/$flr_head.tsv"
    flr_scenario="$1"
    flr_runs="$FLH/$1.runs"
    : > "$flr_runs"
    : > "$flr_runs.suites"
}
flr_log_name() {
    local name="${flr_runs##*/}" stem
    case "$name" in *.runs) stem="${name%.runs}" ;; *) return 2 ;; esac
    case "$stem" in ''|*[!A-Za-z0-9_-]*) return 2 ;; esac
    [ "$flr_runs" = "$FLH/$name" ] && [ ! -L "$FLH" ] && [ -f "$FLH/$name" ] && [ -r "$FLH/$name" ] && [ ! -L "$FLH/$name" ] || return 2
    printf '%s\n' "$name"
}
flr_count_runs() {
    local name
    name=$(flr_log_name) || return 2
    wc -l < "$FLH/$name"
}
flr_sandboxes_clean() {
    local name h
    name=$(flr_log_name) || return 2
    while IFS=$'\t' read -r _ _ h; do [ ! -e "$h" ] || return 1; done < "$FLH/$name"
}
flr_run() {
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$FLH/ledger" FL_FIXTURE_SCENARIO="$flr_scenario" FL_FIXTURE_RUNS="$flr_runs" "$@" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex" 2>&1)
    rc=$?
    record=""
    [ ! -f "$flr_rec" ] || record=$(cat "$flr_rec")
}
flr_row() {
    if grepq "$record" -E "^scripts/test-fl-$1\.sh[[:space:]]+$2([[:space:]]|$)"; then pass "$3"; else fail "$3: rc=$rc record=$record out=$out"; fi
}
flr_header() {
    if grepq "$record" -E "^$1[[:space:]]+$2([[:space:]]|$)"; then pass "$3"; else fail "$3: rc=$rc record=$record out=$out"; fi
}
flr_case reds
flr_run
if [ "$rc" -eq 1 ]; then pass 'FL3a red run rc 1'; else fail "FL3a red run rc=$rc out=$out"; fi
if grepq "$out" -F 'at step: reading the results'; then pass 'FLW3 a red suite is named as a result, not as a failed step'; else fail "FLW3 out=$out"; fi
flr_row a 'fail[[:space:]]+base-pass' 'FL3a first confirmed red'
flr_row b 'fail[[:space:]]+base-pass' 'FL3a second confirmed red'
flr_row c pass 'FL3a later suite still ran'
flr_header jobs 2 'FL3r worker lanes'
flr_header P3_status complete 'FL3l2 head canary used with old base runner'
if [ -f "$flr_runs.mutex" ] && [ "$(wc -l < "$flr_runs.mutex")" -eq 1 ]; then pass 'FL3j one mutex acquisition'; else fail 'FL3j expected one mutex acquisition'; fi
if [ -f "$FLH/ledger" ] && [ "$(wc -l < "$FLH/ledger")" -eq 5 ]; then pass 'FL3m P1/P2 real-HOME ledger rows'; else fail 'FL3m wrong ledger row count'; fi
flr_run
if [ "$rc" -eq 1 ] && grepq "$out" -F 'at step: reading the results'; then pass 'FLW4 a red suite read from the earlier record is named as a result'; else fail "FLW4 rc=$rc out=$out"; fi
flr_case selector-slow; flr_run
if [ "$rc" -eq 2 ] && grepq "$out" -F "over the time limit of 600s at merge base $flr_base" && grepq "$out" -F 'at step: choosing the fast suites'; then pass 'FLW1 a selector over its time limit names the step, the limit and the merge base'; else fail "FLW1 rc=$rc out=$out"; fi
flr_case selector-fail; flr_run
if [ "$rc" -eq 2 ] && grepq "$out" -F 'classifier: suite selection, impacted-selection.sh)' && grepq "$out" -F 'at step: choosing the fast suites'; then pass 'FLW2 a failing selector names the step'; else fail "FLW2 rc=$rc out=$out"; fi
flr_case flake; flr_run; flr_row a 'flaky[[:space:]]+in-pool-retry' 'FL3b in-pool flake'
flr_case parallel; flr_run; flr_row a 'flaky[[:space:]]+parallel-only' 'FL3c isolated pass'
flr_case cap; flr_run; flr_row a 'timeout[[:space:]]+cap-alert' 'FL3d double cap'
flr_case cap-log; flr_run; flr_row a 'timeout[[:space:]]+cap-alert' 'FL3e cap alert line without file'
flr_case capkill; flr_run; flr_row a 'timeout[[:space:]]+cap-kill' 'FLK1 a runner cap kill with no failing assertion is a timeout'
flr_case capkill-assert; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK2 a cap kill that already printed a failing assertion stays a fail, base-checked'
flr_case capkill-nomark; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK3 control: rc 124 with no [CAP EXCEEDED] line stays a fail'
flr_case capkill-similar; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK4 control: a [CAP EXCEEDED] line for a similar suite name stays a fail'
flr_case capkill-first; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK5 a failing assertion in the first attempt'"'"'s log keeps a cap kill a fail'
flr_case capkill-live; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK6 a non-WARN LIVE-STATE row keeps a cap kill a fail'
flr_case capkill-p2; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK7 a P1 failure then a P2 cap kill stays a fail'
flr_case capkill-abort; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK8 an rc-1 abort with no failing row, then a capped retry, stays a fail'
flr_case capkill-abort-nofirst; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK9 a retry after a failed attempt with no first-attempt log stays a fail'
flr_case capkill-both; flr_run; flr_row a 'timeout[[:space:]]+cap-kill' 'FLK10 control: both attempts cap-killed is a timeout'
flr_case capkill-nofirst; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK11 a capped retry with no first-attempt log stays a fail'
flr_case capkill-firstdir; flr_run; flr_row a 'fail[[:space:]]+base-pass' 'FLK12 a capped retry whose first-attempt log is a directory stays a fail'
for scenario in read token witness; do
    flr_case "$scenario"; flr_run
    flr_header status invalid "FL3f invalid $scenario"
    fl_expect "FL3f invalid summary labels diagnostic rows ($scenario)" '^FAST-LOCAL RECORD invalid canary:'
    if [ "$rc" -eq 1 ]; then pass "FL3f $scenario exit"; else fail "FL3f $scenario rc=$rc out=$out"; fi
done
for n in 2 6 124; do
    flr_case "runner$n"; flr_run
    flr_header status invalid "FL3g invalid runner $n"
    flr_header P1_runner_rc "$n" "FL3g runner rc $n"
done
flr_case slots75; flr_run
flr_header status invalid 'FL3r runner rc 75 without a witness line is a refused busy record'
flr_header reason slots-busy 'FL3r runner rc 75 reason is slots-busy'
flr_header P1_runner_rc 75 'FL3r runner rc 75'
fl_expect 'FL3r slots busy line' 'suite slots busy, retry'
flr_case slots5; flr_run
flr_header status invalid 'FL3r runner rc 5 without a witness line is a refused busy record'
flr_header reason slots-busy 'FL3r runner rc 5 reason is slots-busy'
flr_header P1_runner_rc 5 'FL3r runner rc 5'
for scenario in slots75-token:token_in_output slots75-read:env_read slots75-gone:env_gone; do
    flr_case "${scenario%%:*}"; flr_run
    flr_header status invalid "FL3r ${scenario%%:*} keeps the canary failure"
    fl_expect "FL3r ${scenario%%:*} labels the canary" "^FAST-LOCAL RECORD invalid canary:${scenario##*:}\$"
done
mkdir -p "$FLH/acct-home"
flr_case language; flr_run LC_ALL=xx_NONE
flr_switched=$(sed -n 's/.*impacted-suites\.sh: line \([0-9]*\): .*setlocale.*/\1/p' <<< "$out" | while IFS= read -r n; do sed -n "${n}p" "$FLI"; done | grep -v '^LC_ALL=C ')
if [ -n "$record" ] && [ -z "$flr_switched" ]; then pass 'FL the fast list switches the language of bash itself in no forked shell'; else fail "FL language: rc=$rc switched=$flr_switched record=$record out=$out"; fi
flr_case slots75-acct; flr_run LIVE_WITNESS_ACCOUNT_HOME="$FLH/acct-home"
flr_header status invalid 'FL3r slots75-acct keeps the canary failure'
fl_expect 'FL3r slots75-acct labels the canary' '^FAST-LOCAL RECORD invalid canary:account_home'
flr_case budget; flr_run
flr_header status partial 'FL3h partial budget'
flr_row b 'unrun[[:space:]]+budget-exhausted' 'FL3h unreached suite'
flr_scenario=clean
: > "$flr_runs.suites"
flr_run
flr_header status complete 'FL3q retry partial'
if grep -Fxq 'P1 scripts/test-fl-b.sh' "$flr_runs.suites" && grep -Fxq 'P1 scripts/test-fl-c.sh' "$flr_runs.suites" && ! grep -Fxq 'P1 scripts/test-fl-a.sh' "$flr_runs.suites"; then pass 'FL3q only unfinished suites retry'; else fail 'FL3q partial rerun list'; fi
flr_case compare; flr_run
flr_row a pre-existing-base-fail 'FL3l/l3 equal normalized failure'
flr_row b 'fail[[:space:]]+base-differs' 'FL3l3 assertion numbers differ'
flr_row c 'fail[[:space:]]+base-pass' 'FL3l base green'
flr_case missing-base
mkdir -p "$FLH/gitbin"
flr_git=$(command -v git)
cat > "$FLH/gitbin/git" <<EOS
#!/usr/bin/env bash
if [ "\${1:-}" = cat-file ] && [ "\${2:-}" = -e ] && [ "\${3:-}" = "$flr_base:scripts/test-fl-a.sh" ]; then exit 1; fi
exec "$flr_git" "\$@"
EOS
chmod +x "$FLH/gitbin/git"
flr_run PATH="$FLH/gitbin:$PATH"
flr_row a 'fail[[:space:]]+new-suite-fail' 'FL3l4 absent base suite stays red'
if ! grep -q '^P3 ' "$flr_runs.suites"; then pass 'FL3l4 absent suite not run'; else fail 'FL3l4 absent base suite ran'; fi
flr_case compare-leftover
flr_scenario=compare
flr_left="$FLH/himmel_tmp/fast-local/${flr_head:0:12}/base"
mkdir -p "$(dirname "$flr_left")"
git -C "$FLR" worktree add --quiet --detach "$flr_left" "$flr_base"
flr_run
flr_header P3_status complete 'FL3s leftover base worktree replaced'
if [ ! -d "$flr_left" ]; then pass 'FL3s base worktree cleaned'; else fail 'FL3s base worktree survived'; git -C "$FLR" worktree remove --force "$flr_left"; fi
flr_case full; flr_run
flr_header selection_mode full 'FL3i2 full selector fallback'
fl_expect 'FL3i2 visible full fallback' 'FAST-LOCAL SELECTION FULL \(selector-error\)'
flr_case clean; flr_run
flr_header status complete 'FL3q first run complete'
before=$(flr_count_runs) || exit 1
flr_run
if [ "$rc" -eq 0 ] && [ "$(flr_count_runs)" = "$before" ] && [ "$before" -gt 0 ]; then pass 'FL3q cached final rows'; else fail "FL3q cache rc=$rc out=$out"; fi
awk -F '\t' -v OFS='\t' '$1=="scripts/test-fl-a.sh" {$2="fail";$3="isolation-skipped:budget-exhausted"} {print}' "$flr_rec" > "$FLH/iso-skipped" && cp "$FLH/iso-skipped" "$flr_rec"
: > "$flr_runs.suites"
flr_run
if [ "$rc" -eq 0 ] && grep -Fxq 'P1 scripts/test-fl-a.sh' "$flr_runs.suites" && ! grep -Fxq 'P1 scripts/test-fl-b.sh' "$flr_runs.suites"; then pass 'FL3u isolation-skipped:budget-exhausted row retries on rerun'; else fail "FL3u isolation-skipped retry rc=$rc suites=$(tr '\n' ' ' < "$flr_runs.suites")"; fi
flr_row a 'pass' 'FL3u retried row is green'
if [ -f "$flr_rec" ]; then
    for key in mb suites_blob; do
        sed "s/^${key}[[:space:]].*/$key	0000000000000000000000000000000000000000/" "$flr_rec" > "$FLH/stale"
        mv "$FLH/stale" "$flr_rec"
        : > "$flr_runs.suites"
        flr_run
        if [ "$rc" -eq 0 ] && [ "$(wc -l < "$flr_runs.suites")" -eq 3 ]; then pass "FL3q stale $key reruns full list"; else fail "FL3q stale $key did not rerun"; fi
    done
else fail 'FL3q record unavailable for stale-key check'; fi
if [ -s "$FLH/ledger" ] && flr_sandboxes_clean; then pass 'FL3m real-HOME ledger and sandbox cleanup'; else fail 'FL3m ledger missing or canary sandbox survived'; fi
flr_case clean-env; flr_run SUITE_STOP_ON_FAIL=1 SUITE_TIER_MODE=pr SUITE_LOCK_DIR=bad SUITE_CHANGED_SINCE=bad HIMMEL_SUITE_SEMAPHORE_DIR=bad RST_SENTINEL_DIR=bad
flr_row a pass 'FL3t inherited runner controls scrubbed'
flr_case dirty; flr_run; flr_header reason tree-changed 'FL3o tracked mutation invalidates record'
flr_case untracked; flr_run; flr_header reason tree-changed 'FL3o untracked mutation invalidates record'
flr_case before-dirty; touch "$FLR/throwaway"; flr_run
if [ "$rc" -eq 2 ] && [ ! -e "$flr_rec" ]; then pass 'FL3o dirty before run refused'; else fail "FL3o dirty before run rc=$rc"; fi
flr_case wrong-head
flr_head="$flr_base"; flr_rec="$FLR/.git/fast-local/$flr_head.tsv"; flr_run
if [ "$rc" -eq 2 ] && [ ! -e "$flr_rec" ]; then pass 'FL3o wrong head refused'; else fail "FL3o wrong head rc=$rc"; fi
flr_case bad-head
flr_head=not-a-commit; flr_rec="$FLR/.git/fast-local/$flr_head.tsv"; flr_run
if [ "$rc" -eq 2 ] && [ ! -e "$flr_rec" ]; then pass 'FL3i unresolved head refused'; else fail "FL3i unresolved head rc=$rc"; fi
flr_hold_mutex() {
    local ready="$1" duration="$2" release="${3:-}"
    . "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
    local HIMMEL_SUITE_SEMAPHORE_DIR="$FLH/mutex" HIMMEL_SUITE_SLOTS=1
    export -n HIMMEL_SUITE_SEMAPHORE_DIR HIMMEL_SUITE_SLOTS
    suite_sem_acquire fixture fixture || exit 1
    trap suite_sem_release EXIT
    : > "$ready"
    if [ -z "$release" ]; then
        sleep "$duration"
    else
        until [ -e "$release" ] || ! kill -0 "$$" 2>/dev/null; do sleep .1; done
    fi
}
flr_case mutex
(flr_hold_mutex "$FLH/mutex-ready" 8) &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/mutex-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
flr_run
flr_header status partial 'FL3i-mx lock wait partial'
flr_row a 'unrun[[:space:]]+lock-wait-expired' 'FL3i-mx deferred'
if [ "$rc" -eq 2 ]; then pass 'FL3i-mx busy mutex rc 2'; else fail 'FL3i-mx busy mutex contract'; fi
wait "$flr_holder"
flr_case interrupt
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=interrupt FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/interrupted.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$flr_runs.started" ] || ! kill -0 "$flr_pid" 2>/dev/null; then break; fi
    sleep .1
done
if [ -e "$flr_runs.started" ]; then kill -TERM "$flr_pid"; fi
wait "$flr_pid"; rc=$?
record=""; [ ! -f "$flr_rec" ] || record=$(cat "$flr_rec")
flr_header reason interrupted 'FL3k signal invalidation'
if [ "$rc" -eq 130 ] && [ ! -d "$FLH/mutex/slot-1" ]; then pass 'FL3k interrupted rc 130 and mutex released'; else fail "FL3k interrupted rc=$rc"; fi
fl_child_name=$(flr_log_name) || exit 1
if [ -f "$FLH/$fl_child_name.child" ] && [ ! -L "$FLH/$fl_child_name.child" ]; then
    fl_grandchild=$(cat "$FLH/$fl_child_name.child")
    case "$fl_grandchild" in
        ''|*[!0-9]*) fail 'FL3k missing child identity' ;;
        *) fl_child_stat=$(ps -p "$fl_grandchild" -o stat=) || fl_child_stat=""
           case "$fl_child_stat" in ''|*Z*) pass 'FL3k runner child stopped before mutex release' ;; *) fail 'FL3k runner child survived interrupt' ;; esac ;;
    esac
else fail 'FL3k child marker missing'; fi
flr_case interrupt-late
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=interrupt-late FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/interrupted-late.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$flr_runs.started" ] || ! kill -0 "$flr_pid" 2>/dev/null; then break; fi
    sleep .1
done
fl_interrupt_start=$SECONDS
if [ -e "$flr_runs.started" ]; then kill -TERM "$flr_pid"; else fail 'FLP late interrupt readiness missing'; fi
wait "$flr_pid"; rc=$?
fl_child_name=$(flr_log_name) || exit 1
if [ -f "$FLH/$fl_child_name.late-child" ] && [ ! -L "$FLH/$fl_child_name.late-child" ]; then
    fl_grandchild=$(cat "$FLH/$fl_child_name.late-child")
    case "$fl_grandchild" in
        ''|*[!0-9]*) fail 'FLP late child identity missing' ;;
        *) fl_child_stat=$(ps -p "$fl_grandchild" -o stat=) || fl_child_stat=""
           case "$fl_child_stat" in
               ''|*Z*) pass 'FLP late descendant stopped before release' ;;
               *) fail 'FLP late descendant survived cleanup'
                  if [ "$(ps -p "$fl_grandchild" -o comm=)" = sleep ]; then kill -KILL "$fl_grandchild" 2>/dev/null || :; fi ;;
           esac ;;
    esac
else fail 'FLP late descendant control did not fire'; fi
if [ "$rc" -eq 130 ] && [ "$((SECONDS - fl_interrupt_start))" -le 35 ]; then pass 'FLP interrupt returns within hard grace'; else fail "FLP interruption rc=$rc elapsed=$((SECONDS - fl_interrupt_start))"; fi
flr_case survivor-guard
sleep 20 &
fl_survivor=$!
printf '%s\n' "$fl_survivor" > "$FLH/mutex/interrupted.tsv"
flr_run
if [ "$rc" -eq 2 ] && [ ! -s "$flr_runs" ] && grepq "$record" -E '^reason[[:space:]]+interrupted-survivors$'; then
    pass 'FLP live survivor blocks next run'
else fail "FLP survivor guard rc=$rc record=$record"; fi
kill -TERM "$fl_survivor" 2>/dev/null || :
wait "$fl_survivor" 2>/dev/null || :
flr_run
if [ "$rc" -eq 0 ] && [ ! -e "$FLH/mutex/interrupted.tsv" ]; then pass 'FLP exited survivor permits fresh run'; else fail "FLP exited survivor rc=$rc out=$out"; fi
flr_case mac
mkdir -p "$FLH/bin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FLH/bin/nproc"
printf '#!/usr/bin/env bash\n[ "$*" = "-n hw.ncpu" ] && echo 12\n' > "$FLH/bin/sysctl"
chmod +x "$FLH/bin/nproc" "$FLH/bin/sysctl"
flr_run HIMMEL_WORKER=0 HIMMEL_CONSOLE_LEG=0 PATH="$FLH/bin:$PATH"
flr_header jobs 3 'FL3r sysctl CPU fallback'
flr_case symlink
mkdir -p "$FLR/.git/fast-local"
ln -s "$FLH/target" "$flr_rec"
flr_run
if [ "$rc" -eq 2 ] && [ -L "$flr_rec" ] && [ ! -e "$FLH/target" ]; then pass 'FL3p record symlink refused'; else fail "FL3p record symlink rc=$rc"; fi
flr_case symlink-dir
mv "$FLR/.git/fast-local" "$FLR/.git/fast-local-old"
ln -s "$FLH/target-dir" "$FLR/.git/fast-local"
flr_run
if [ "$rc" -eq 2 ] && [ ! -e "$FLH/target-dir" ]; then pass 'FL3p directory symlink refused'; else fail "FL3p directory symlink rc=$rc"; fi
rm "$FLR/.git/fast-local"
mv "$FLR/.git/fast-local-old" "$FLR/.git/fast-local"
flr_finished() {
    local run file far
    rm -rf "$FLH/finished"
    run=$(sed -n 's/^run_id[[:space:]]*//p' "$flr_rec") && [ -n "$run" ] && far="$FLH/himmel_tmp/fast-local/${flr_head:0:12}/$run" && mv "$FLR/.git/fast-local/$flr_head.d/$run" "$FLH/finished" && mv "$flr_rec" "$FLH/finished/record" || return 1
    find "$FLH/finished" -type f | while IFS= read -r file; do
        sed -e "s#$far/base#/there/base#g" -e "s#$far/tmp#/there/tmp#g" -e "s#$FLR#/there/tree#g" -e "s#$FLH#/there/home#g" "$file" > "$FLH/far-file" && mv "$FLH/far-file" "$file"
    done
    printf 'top\t/there/tree\nbase\t/there/base\ntmp\t/there/tmp\nhome\t/there/home\n' > "$FLH/finished/roots"
}
flr_from_run() {
    : > "$flr_runs.suites"
    : > "$flr_runs"
    rm -f "$flr_runs.mutex"
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$FLH/ledger" FL_FIXTURE_SCENARIO="$flr_scenario" FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex" --from-run "$FLH/finished" "$@" 2>&1)
    rc=$?
    record=""
    [ ! -f "$flr_rec" ] || record=$(cat "$flr_rec")
}
flr_nothing_ran() { [ ! -s "$flr_runs.suites" ] && [ ! -s "$flr_runs" ] && [ ! -e "$flr_runs.mutex" ]; }
flr_result() {
    awk -F '\t' '$1=="run_id" {run="/" $2 "/"}
        /^scripts\// {at=index($3,run); if (run!="" && at) $3=substr($3,1,at) "<run>" substr($3,at+length(run)-1); print $1,$2,$3}
        /^(status|reason|P[123]_status|P[123]_runner_rc)\t/ {print $1,$2}' "$flr_rec"
}
flr_invalid() {
    local out rc
    grepq "$record" -E '^status[[:space:]]+invalid$' || return 1
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 FL_FIXTURE_SCENARIO="$flr_scenario" bash "$FLI" --fast-local-gate "$flr_base..$flr_head" --gate-source anchor 2>&1); rc=$?
    [ "$rc" -eq 1 ] && grepq "$out" '^verdict invalid'
}
for scenario in clean reds compare budget flake cap capkill; do
    flr_case "$scenario"; flr_run
    here_rc=$rc here=$(flr_result)
    flr_finished || fail "FL9 $scenario: the finished run could not be taken"
    flr_from_run
    if [ "$rc" = "$here_rc" ] && [ -n "$here" ] && [ "$(flr_result)" = "$here" ]; then pass "FL9 $scenario: a finished run gives the result of a run here"; else fail "FL9 $scenario: rc=$rc want=$here_rc result=$(flr_result) want=$here out=$out"; fi
    if flr_nothing_ran; then pass "FL9 $scenario: nothing starts here"; else fail "FL9 $scenario: something started here: $(cat "$flr_runs.suites")"; fi
done
flr_case reds; flr_run
flr_finished || fail 'FL9 the finished run could not be taken'
flr_from_run --into "$FLH/trial-records"
if [ "$rc" -eq 1 ] && [ ! -e "$flr_rec" ] && [ -f "$FLH/trial-records/$flr_head.tsv" ]; then pass 'FL9 --into keeps the record out of the repository'; else fail "FL9 --into: rc=$rc out=$out"; fi
flr_from_run
flr_from_run
if [ "$rc" -eq 1 ] && flr_nothing_ran; then pass 'FL9 a red record stays red'; else fail "FL9 a red record: rc=$rc out=$out"; fi
flr_other=0123456789abcdef0123456789abcdef01234567
for edit in record:status:invalid record:status: P1/header:P1_canary_exit:x "record:tree:$flr_other" record:tree: record:tree:- "record:mb:$flr_other" record:mb: record:mb:-; do
    flr_case clean; flr_run
    flr_finished || fail 'FL9 the finished run could not be taken'
    file=${edit%%:*} edit=${edit#*:}
    awk -F '\t' -v OFS='\t' -v key="${edit%%:*}" -v value="${edit#*:}" '$1==key && value=="-" {next} $1==key {$2=value} {print}' "$FLH/finished/$file" > "$FLH/far-file" && mv "$FLH/far-file" "$FLH/finished/$file"
    flr_from_run
    left=1
    if [ "$file" = record ]; then [ -e "$flr_rec" ] || left=0; elif flr_invalid; then left=0; fi
    if [ "$rc" -eq 2 ] && [ "$left" -eq 0 ] && flr_nothing_ran; then pass "FL9 refused: $file with $edit"; else fail "FL9 $file with $edit: rc=$rc out=$out record=$record"; fi
done
flr_case clean; flr_run
flr_finished || fail 'FL9 the finished run could not be taken'
sed '$d' "$FLH/finished/P1/list" > "$FLH/far-file" && mv "$FLH/far-file" "$FLH/finished/P1/list"
flr_from_run
if [ "$rc" -eq 2 ] && flr_nothing_ran && grepq "$out" 'another list for P1'; then pass 'FL9 refused: another list of suites'; else fail "FL9 another list: rc=$rc out=$out"; fi
for words in "--from-run finished --fast-local $flr_base..$flr_head" "--check $flr_base..$flr_head --from-run $FLH/finished" "--fast-local $flr_base..$flr_head --into $FLH/none" "--check $flr_base..$flr_head --record --into $FLH/none"; do
    # shellcheck disable=SC2086
    out=$(cd "$FLR" && env HOME="$FLH" bash "$FLI" $words 2>&1); rc=$?
    if [ "$rc" -eq 2 ] && [ ! -e "$FLH/none" ]; then pass "FL9 refused: ${words%% *}"; else fail "FL9 $words: rc=$rc out=$out"; fi
done
flr_case real-home
out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=clean FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ -d "$FLH/.himmel/locks/fast-local.sem" ]; then pass 'FL3n mutex under real HOME'; else fail "FL3n real HOME mutex rc=$rc out=$out"; fi
out=$(cd "$FLR" && HOME="$FLH" HIMMEL_CANARY_HOME="$FLH" bash "$FLI" --fast-local "$flr_base..$flr_head" 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass 'FL3n nested canary without overrides refused'; else fail "FL3n nested canary rc=$rc"; fi
rm -f "$FLV"
out=$(cd "$FLX" && HOME="$FLH" bash "$FLI" --fast-local "$fl_untrusted..HEAD" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'FAST-LOCAL UNAVAILABLE (untrusted-base-ref' && [ ! -e "$FLX/sentinel" ]; then pass 'FL3i3 untrusted base refused'; else fail "FL3i3 untrusted base: rc=$rc out=$out"; fi

echo "== fast-local check =="
flr_phase() {
    sed "s/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=$1/; s/^FL_LOCK_WAIT=1800$/FL_LOCK_WAIT=2/" "$IS" > "$FLI"
}
flr_check() {
    local suite="$1" verdict="$2"; shift 2
    for s in a b c; do
        if [ "$s" = "$suite" ]; then printf 'SUITE scripts/test-fl-%s.sh = %s\n' "$s" "$verdict"
        else printf 'SUITE scripts/test-fl-%s.sh = SKIP ruled workflow-chief-fixture fixture\n' "$s"; fi
    done > "$FLH/check.verdicts"
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 FL_FIXTURE_SCENARIO="$flr_scenario" HIMMEL_FAST_LOCAL_TELEMETRY="$FLH/check.jsonl" "$@" bash "$FLI" --check "$flr_base..$flr_head" --from-file "$FLH/check.verdicts" 2>&1)
    rc=$?
}
flr_check_expect() {
    if [ "$rc" -eq "$1" ] && grepq "$out" -E "$2"; then pass "$3"; else fail "$3: rc=$rc out=$out"; fi
}
for phase in shadow enforce; do
    flr_phase "$phase"
    bad_ci_rc=0 bad_ci_text='FAST-LOCAL WARN'
    if [ "$phase" = enforce ]; then bad_ci_rc=1; bad_ci_text='CI NOT ACCEPTED'; fi
    flr_case "check-$phase-missing"
    flr_check a CI
    flr_check_expect "$bad_ci_rc" "$bad_ci_text.*scripts/test-fl-a.sh" "FL5a $phase missing CI"
    flr_check a PASS
    flr_check_expect 1 'PASS NOT ACCEPTED.*missing' "FL5d $phase missing PASS"
    flr_check a 'SKIP free text'
    flr_check_expect 1 'SKIP NOT ACCEPTED' "FL5h $phase free-text skip"
    flr_check a 'SKIP ruled workflow-chief-fixture reason'
    if [ "$rc" -eq 0 ]; then pass "FL5h $phase ruled skip"; else fail "FL5h ruled skip:rc=$rc out=$out"; fi
    for scenario in cap budget skip flake compare; do
        flr_case "check-$phase-$scenario"
        flr_scenario="$scenario"
        flr_run
        suite=a; [ "$scenario" != budget ] || suite=b
        flr_check "$suite" CI
        flr_check_expect 0 'FAST-LOCAL DEFERRED.*scripts/test-fl-' "FL5b $phase $scenario deferral"
        flr_check "$suite" PASS
        flr_check_expect 1 'PASS NOT ACCEPTED' "FL5d $phase $scenario PASS"
    done
    for scenario in reds token; do
        flr_case "check-$phase-$scenario"
        flr_scenario="$scenario"
        flr_run
        flr_check a CI
        flr_check_expect "$bad_ci_rc" "$bad_ci_text.*scripts/test-fl-a.sh" "FL5c $phase $scenario CI"
        flr_check a PASS
        flr_check_expect 1 'PASS NOT ACCEPTED' "FL5d $phase $scenario PASS"
    done
    flr_case "check-$phase-pass"; flr_run
    flr_check a PASS
    if [ "$rc" -eq 0 ]; then pass "FL5e $phase standing PASS"; else fail "FL5e $phase standing PASS rc=$rc out=$out"; fi
    flr_check a CI
    flr_check_expect "$bad_ci_rc" "$bad_ci_text.*record shows pass" "FL5c $phase recorded pass must be PASS"
    for wiring in hook config; do
        flr_case "check-$phase-$wiring"
        case "$wiring" in
            hook) printf 'exit 0\n' > "$FLR/scripts/hooks/check-cr-before-push.sh" ;;
            config) : > "$FLR/.pre-commit-config.yaml" ;;
        esac
        git -C "$FLR" commit -qam "remove fixture $wiring"
        flr_head=$(git -C "$FLR" rev-parse HEAD)
        flr_check a 'SKIP ruled workflow-chief-fixture fixture'
        flr_check_expect "$bad_ci_rc" 'FAST-LOCAL WIRING REMOVED' "FL5i $phase removed $wiring"
    done
done
if [ "$(sed -n 's/^FAST_LOCAL_PHASE=//p' "$IS")" = enforce ]; then pass 'FL8a committed phase is enforce'; else fail 'FL8a committed phase must be enforce'; fi
sed "s/^FL_LOCK_WAIT=1800$/FL_LOCK_WAIT=2/" "$IS" > "$FLI" || exit 1
grep -q '^FAST_LOCAL_PHASE=enforce$' "$FLI" || fail 'FL8a fixture copy is not the committed enforce script'
flr_case check-committed-phase
flr_check a CI
flr_check_expect 1 'CI NOT ACCEPTED.*scripts/test-fl-a.sh' 'FL8b committed script refuses CI for a fast suite with no record'
flr_case check-committed-phase-red; flr_scenario=reds; flr_run
flr_check a CI
flr_check_expect 1 'CI NOT ACCEPTED.*scripts/test-fl-a.sh' 'FL8c committed script refuses CI for a fast suite recorded red'
flr_check a PASS
flr_check_expect 1 'PASS NOT ACCEPTED' 'FL8d committed script refuses PASS for a fast suite recorded red'
flr_phase enforce
flr_case check-stale; flr_run
if [ -f "$flr_rec" ]; then
    cp "$flr_rec" "$FLH/standing"
    for key in head tree mb suites_blob lister; do
        sed "s/^${key}[[:space:]].*/$key	0000000000000000000000000000000000000000/" "$FLH/standing" > "$flr_rec"
        flr_check a PASS
        flr_check_expect 1 'PASS NOT ACCEPTED.*stale' "FL5f stale $key"
    done
    cp "$FLH/standing" "$flr_rec"
    flr_check a PASS
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 FL_FIXTURE_SCENARIO="$flr_scenario" bash "$FLI" --check "$flr_base..$flr_head" --from-file "$FLH/check.verdicts" --record --branch fixture --head "$flr_head" 2>&1); rc=$?
    if [ "$rc" -eq 0 ] && jq -e 'select(.kind=="impacted") | .local_pass | index("scripts/test-fl-a.sh") != null' "$FLR/.git/cr-critic-scores.jsonl" >/dev/null; then pass 'FL5e recorded local_pass'; else fail "FL5e local_pass rc=$rc out=$out"; fi
    run_id=$(awk -F '\t' '$1=="run_id" {print $2}' "$flr_rec")
    printf 'extra\n' >> "$FLR/.git/fast-local/$flr_head.d/$run_id/P1/manifest"
    flr_check a PASS
    flr_check_expect 1 'PASS NOT ACCEPTED.*invalid' 'FL5g manifest hash mismatch'
else fail 'FL5f missing fixture record'; fi
flr_case check-branch-phase
mkdir -p "$FLR/scripts/cr"
sed 's/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=shadow/' "$IS" > "$FLR/scripts/cr/impacted-suites.sh"
git -C "$FLR" add scripts/cr/impacted-suites.sh
git -C "$FLR" commit -qm 'branch fixture phase'
flr_head=$(git -C "$FLR" rev-parse HEAD)
flr_check a CI
flr_check_expect 1 'CI NOT ACCEPTED' 'FL5j anchor phase overrides branch phase'
flr_check a PASS HIMMEL_SUITES_LOCAL=1
if [ "$rc" -eq 0 ]; then pass 'FL5k all-local behavior unchanged'; else fail "FL5k rc=$rc out=$out"; fi
if [ -s "$FLH/check.jsonl" ] && jq -e 'select(.caller=="check" and .phase=="shadow")' "$FLH/check.jsonl" >/dev/null; then pass 'FL5a shadow telemetry'; else fail 'FL5a shadow telemetry missing'; fi
flr_phase shadow

echo "== fast-local-gate =="
flr_gate() {
    local gate_source="$1"; shift
    out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 FL_FIXTURE_SCENARIO="$flr_scenario" HIMMEL_FAST_LOCAL_TELEMETRY="$FLH/gate.jsonl" "$@" bash "$FLI" --fast-local-gate "$flr_base..$flr_head" --gate-source "$gate_source" 2>&1)
    rc=$?
}
flr_gate_expect() {
    local want
    case "$2" in ok) want=0 ;; error*) want=2 ;; *) want=1 ;; esac
    if [ "$rc" -eq "$want" ] && [ "$(printf '%s\n' "$out" | sed -n '1p')" = "phase $1" ] && grepq "$out" -E "^verdict $2([[:space:]]|$)"; then pass "$3"; else fail "$3: rc=$rc out=$out"; fi
}
for phase in shadow enforce; do
    flr_phase "$phase"
    flr_case "gate-$phase-missing"
    flr_gate anchor
    flr_gate_expect "$phase" missing "FL6b-d $phase missing record"
    fl_expect "FL6b-d $phase remedy" '^command bash .*--fast-local'
    out=$(cd "$FLR" && HOME="$FLH" HIMMEL_TEST_FIXTURE=1 bash "$FLI" --fast-local-gate --gate-source anchor 2>&1); rc=$?
    flr_gate_expect "$phase" error "FL6b-a $phase usage phase first"
    flr_head=bad-head
    flr_gate anchor
    flr_gate_expect "$phase" error "FL6b-a $phase bad head phase first"
    flr_case "gate-$phase-ok"; flr_scenario=cap; flr_run
    flr_gate anchor
    flr_gate_expect "$phase" ok "FL6b-b $phase valid deferrals"
    if [ "$rc" -eq 0 ] && grepq "$out" '^WARN .*test-fl-a.sh'; then pass "FL6b-b $phase deferred warning"; else fail "FL6b-b warning rc=$rc out=$out"; fi
    flr_case "gate-$phase-reds"; flr_scenario=reds; flr_run
    flr_gate anchor
    flr_gate_expect "$phase" fail "FL6b-c $phase failing record"
    fl_expect "FL6b-c $phase first RED" '^RED scripts/test-fl-a.sh '
    fl_expect "FL6b-c $phase second RED" '^RED scripts/test-fl-b.sh '
    fl_expect "FL6b-c $phase exact command" '^command bash .*--fast-local'
    flr_case slots75; flr_run
    flr_gate anchor
    flr_gate_expect "$phase" invalid "FL6b-e $phase busy runner record refuses the push"
    fl_expect "FL6b-e $phase busy message" 'suite slots busy, retry'
    flr_case "gate-$phase-norun"
    flr_ready="$FLH/norun-ready-$phase" flr_release="$FLH/norun-release-$phase"
    (flr_hold_mutex "$flr_ready" 0 "$flr_release") &
    flr_holder=$!
    for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
        if [ -e "$flr_ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
        sleep .1
    done
    flr_run
    : > "$flr_release"
    wait "$flr_holder"
    flr_row a 'unrun[[:space:]]+lock-wait-expired' "FL6b-m $phase record ran no suite"
    flr_gate anchor
    flr_gate_expect "$phase" 'invalid no-suite-ran' "FL6b-m $phase a record that ran no suite is refused"
    fl_expect "FL6b-m $phase names cause and rerun" '^no suite ran: suite slots were busy; rerun when slots free$'
    fl_expect "FL6b-m $phase exact command" '^command bash .*--fast-local'
    awk -F '\t' -v OFS='\t' '$2=="unrun" {$3="budget-exhausted"} {print}' "$flr_rec" > "$FLH/norun-budget" && cp "$FLH/norun-budget" "$flr_rec"
    flr_gate anchor
    flr_gate_expect "$phase" 'invalid no-suite-ran' "FL6b-o $phase a budget-only record that ran no suite is refused"
    fl_expect "FL6b-o $phase names the budget cause" '^no suite ran: the run budget or deadline expired first; rerun$'
    flr_case "gate-$phase-budget"; flr_scenario=budget; flr_run
    flr_row a pass "FL6b-n $phase control has a real pass"
    flr_row b 'unrun[[:space:]]+budget-exhausted' "FL6b-n $phase control has a deferral"
    flr_gate anchor
    flr_gate_expect "$phase" ok "FL6b-n $phase passes plus budget-exhausted rows are accepted"
done
flr_phase enforce
flr_case gate-stale; flr_run
cp "$flr_rec" "$FLH/gate-standing"
for key in head tree mb; do
    sed "s/^${key}[[:space:]].*/$key	0000000000000000000000000000000000000000/" "$FLH/gate-standing" > "$flr_rec"
    for source in anchor archive-fallback; do
        flr_gate "$source"
        flr_gate_expect enforce stale "FL6b-d/i $source stale $key"
    done
done
cp "$FLH/gate-standing" "$flr_rec"
chmod 000 "$flr_rec"
if [ ! -r "$flr_rec" ]; then
    flr_gate anchor
    flr_gate_expect enforce error 'FL6b-a unreadable record phase first'
fi
chmod 600 "$flr_rec"
sed 's/^status[[:space:]].*/status	invalid/' "$FLH/gate-standing" > "$flr_rec"
flr_gate anchor
flr_gate_expect enforce invalid 'FL6b-d invalid record'
cp "$FLH/gate-standing" "$flr_rec"
run_id=$(awk -F '\t' '$1=="run_id" {print $2}' "$flr_rec")
printf 'extra\n' >> "$FLR/.git/fast-local/$flr_head.d/$run_id/P1/manifest"
flr_gate anchor
flr_gate_expect enforce invalid 'FL6b-d tampered manifest'
flr_case gate-lister; flr_run
printf 'scripts/test-fl-a.sh\t^no-such-path$\n' >> "$FLA/scripts/ci/tree-invariant-suites.txt"
flr_gate anchor FL_FIXTURE_CLASS_SENTINEL="$FLH/classifier-sentinel"
flr_gate_expect enforce stale 'FL6b-f anchor rejects lister mismatch'
if [ ! -e "$FLH/classifier-sentinel" ]; then pass 'FL6b-f anchor never reclassifies'; else fail 'FL6b-f anchor executed classifier'; fi
flr_gate archive-fallback FL_FIXTURE_CLASS_SENTINEL="$FLH/classifier-sentinel"
flr_gate_expect enforce ok 'FL6b-g archived lister mismatch with same F'
fl_expect 'FL6b-g mismatch warning' '^WARN lister-mismatch \(archive-fallback\)'
if [ -s "$FLH/classifier-sentinel" ] && jq -e 'select(.gate_source=="archive-fallback" and .lister_mismatch==1 and .verdict=="ok")' "$FLH/gate.jsonl" >/dev/null; then pass 'FL6b-g recompute and telemetry'; else fail 'FL6b-g fallback classification/telemetry missing'; fi
flr_scenario=gate-skew
flr_gate archive-fallback
flr_gate_expect enforce 'error lister-copy-skew' 'FL6b-h differing F is copy skew'
fl_expect 'FL6b-h remedy anchor/update' 'HIMMEL_REPO.*himmel-update'
flr_scenario=clean
before=$(find "$FLR/.git/fast-local" "$FLH/mutex" "$FLH/himmel_tmp" -print | LC_ALL=C sort)
n_before=$(flr_count_runs) || exit 1
flr_gate archive-fallback
after=$(find "$FLR/.git/fast-local" "$FLH/mutex" "$FLH/himmel_tmp" -print | LC_ALL=C sort)
if [ "$before" = "$after" ] && [ "$n_before" = "$(flr_count_runs)" ]; then pass 'FL6b-j gate read-only'; else fail 'FL6b-j gate altered scratch or ran suites'; fi
flr_saved_base="$flr_base"
flr_base=bad-base
flr_gate anchor
flr_gate_expect enforce error 'FL6b-e bad base error phase first'
flr_base="$flr_saved_base"
mkdir -p "$FLH/gate-state"
out=$(cd "$FLR" && env -u HIMMEL_FAST_LOCAL_TELEMETRY HOME="$FLH" HIMMEL_TEST_FIXTURE=1 bash "$FLI" --fast-local-gate "$flr_base..$flr_head" --gate-source archive-fallback --state-dir "$FLH/gate-state" 2>&1); rc=$?
if [ ! -e "$FLH/gate-state/fast-local-gate.jsonl" ]; then pass 'FL6b-k fixture telemetry opt-in only'; else fail 'FL6b-k fixture wrote unsolicited telemetry'; fi
out=$(cd "$FLR" && env -u HIMMEL_FAST_LOCAL_TELEMETRY HOME="$FLH" HIMMEL_TEST_FIXTURE=0 bash "$FLI" --fast-local-gate "$flr_base..$flr_head" --gate-source archive-fallback --state-dir "$FLH/gate-state" 2>&1); rc=$?
if [ -f "$FLH/gate-state/fast-local-gate.jsonl" ] && [ "$(wc -l < "$FLH/gate-state/fast-local-gate.jsonl")" -eq 1 ] && jq -e '.caller=="prepush" and .phase=="enforce" and .gate_source=="archive-fallback"' "$FLH/gate-state/fast-local-gate.jsonl" >/dev/null; then pass 'FL6b-k override telemetry row'; else fail 'FL6b-k missing override telemetry'; fi
if jq -es 'length > 0 and all(.[]; .v == 1 and (.ts | type == "string" and length > 0) and (.host | type == "string" and length > 0) and .source == "impacted-suites" and .kind == "fast-local-gate")' "$FLH/check.jsonl" "$FLH/gate.jsonl" "$FLH/gate-state/fast-local-gate.jsonl" >/dev/null; then pass 'FL6b-l telemetry envelope'; else fail 'FL6b-l missing telemetry envelope'; fi
flr_phase shadow

echo "== fast-local record integrity regressions =="
flr_case cap-prefix; flr_run
flr_row a 'timeout[[:space:]]+cap-alert' 'FLR1 scan-root-prefixed cap remains timeout'
flr_case flake-ledger; flr_run
flr_row a 'flaky[[:space:]]+in-pool-retry' 'FLR2 scan-root-prefixed flake ledger remains flaky'
flr_case compare-brackets; flr_run
flr_row a 'fail[[:space:]]+base-differs' 'FLR3 bracketed assertion numbers are not PIDs'
flr_case missing-log; flr_run
flr_row a 'fail[[:space:]]+base-check-invalid' 'FLR4 phase summary cannot stand in for failure log'
flr_case budget-missing; flr_run
flr_header status invalid 'FLR5 missing budget row without unreached evidence invalidates record'
flr_header reason manifest-incomplete 'FLR5 missing budget row reason'
flr_case wrong-override; flr_run HIMMEL_TEST_FIXTURE=0
if [ "$rc" -eq 2 ] && [ ! -e "$flr_rec" ]; then pass 'FLR6 production mutex override refused'; else fail "FLR6 production mutex override accepted: rc=$rc out=$out"; fi
flr_case prune
flr_old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir -p "$FLR/.git/fast-local/$flr_old.d"
printf 'old\n' > "$FLR/.git/fast-local/$flr_old.tsv"
printf 'old\n' > "$FLR/.git/fast-local/.$flr_old.tsv.tmp.123"
lx_old 20 "$FLR/.git/fast-local/$flr_old.tsv" "$FLR/.git/fast-local/$flr_old.d" "$FLR/.git/fast-local/.$flr_old.tsv.tmp.123"
flr_run
if [ ! -e "$FLR/.git/fast-local/$flr_old.tsv" ] && [ ! -e "$FLR/.git/fast-local/$flr_old.d" ] && [ ! -e "$FLR/.git/fast-local/.$flr_old.tsv.tmp.123" ]; then pass 'FLR7 expired records and temps pruned'; else fail 'FLR7 prune left expired record or temp'; fi
flr_case three-reds; flr_run
for s in a b c; do flr_row "$s" 'fail[[:space:]]+base-pass' "FLR8 simultaneous class-A red $s"; done
flr_gate anchor
if [ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c '^RED scripts/test-fl-')" -eq 3 ]; then pass 'FLR8 gate names all three reds'; else fail "FLR8 gate missed a red: $out"; fi

echo "== fast-local P3 needs a merge-base runner that declares protocol 2 =="
flr_p3_runs() { grep -c '^P3' "$flr_runs" || :; }
flr_case reds; flr_run
if [ "$(flr_p3_runs)" = 1 ]; then pass 'FL-P3v2 a version-2 base runs P3'; else fail "FL-P3v2 P3 runs=$(flr_p3_runs) out=$out"; fi
flr_header P3_status complete 'FL-P3v2 P3 completes'
flr_v2_base=$flr_base
flr_p3_base() {
    git -C "$FLR" reset -q --hard "$flr_v2_base" || exit 1
    python3 -c 'import sys; p=sys.argv[1]; s=open(p).read(); d="readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=2\n"; assert d in s; open(p,"w").write(eval(sys.argv[2]))' \
        "$FLR/scripts/ci/run-shell-tests.sh" "$1" || exit 1
    git -C "$FLR" commit -qam 'chore: fixture base variant' || exit 1
    flr_base=$(git -C "$FLR" rev-parse HEAD)
    git -C "$FLR" update-ref refs/remotes/origin/main "$flr_base"
}
flr_p3_refused() {
    flr_p3_base "$3"
    flr_case reds; flr_run
    if [ "$(flr_p3_runs)" = 0 ] && [ "$rc" -ne 0 ]; then pass "$1 no P3 run, non-zero rc"; else fail "$1 P3 runs=$(flr_p3_runs) rc=$rc out=$out"; fi
    flr_row a "fail[[:space:]]+$2" "$1 row names $2"
    flr_header status complete "$1 head status stays complete"
}
flr_p3_refused FL-P3legacy base-runner-legacy 's.replace(d, "")'
flr_p3_refused FL-P3legacy-marker base-runner-legacy 's.replace(d, ": \"${HIMMEL_SUITE_HOST_LOCK_HELD:-}\"\n")'
flr_p3_refused FL-P3unknown-3 base-runner-protocol-unknown 's.replace(d, d.replace("=2", "=3"))'
flr_p3_refused FL-P3unknown-twice base-runner-protocol-unknown 's.replace(d, d + d)'
flr_p3_refused FL-P3unknown-both base-runner-protocol-unknown 's.replace(d, d + d.replace("=2", "=3"))'
flr_p3_refused FL-P3unknown-buried base-runner-protocol-unknown 's.replace(d, "_never() {\n" + d + "}\n")'
git -C "$FLR" reset -q --hard "$flr_v2_base" || exit 1
flr_base=$flr_v2_base
git -C "$FLR" update-ref refs/remotes/origin/main "$flr_base"

echo "== fast-local concurrency and comparison integrity =="
flr_case p3-invalid; flr_run
flr_header status complete 'FLC2 P3 does not poison head phase status'
flr_header P3_status invalid 'FLC2 P3 canary invalid'
flr_row a 'fail[[:space:]]+base-check-invalid' 'FLC2 invalid P3 never softens red'
flr_scenario=retry-unrun; flr_run
flr_row a 'fail[[:space:]]+base-check-invalid' 'FLR incomplete retry preserves confirmed red'
flr_scenario=compare; flr_run
flr_row a pre-existing-base-fail 'FLR incomplete base comparison retries and obtains valid evidence'
flr_case compare-duration; flr_run
flr_row a 'fail[[:space:]]+base-differs' 'FLR duration assertion operands preserved'
flr_case runner1-clean; flr_run
flr_header status invalid 'FLC5 unsuccessful complete phase cannot be all PASS'
flr_header reason runner-manifest-mismatch 'FLC5 mismatch reason'
flr_case all-skip; flr_run
flr_header status complete 'FLC5S all-capability-skipped run has only deferrals'
for s in a b c; do flr_row "$s" skip "FLC5S $s remains skip, not PASS"; done
flr_case changed-phase-list; flr_run
if [ "$rc" -eq 2 ] && grepq "$record" -E '^status[[:space:]]+invalid$'; then pass 'FLP phase list symlink refused'; else fail "FLP phase list symlink rc=$rc record=$record out=$out"; fi
for scenario in phase-header-link phase-rows-link; do
    flr_case "$scenario"; flr_run
    name=$(flr_log_name) || exit 1
    if [ "$rc" -eq 2 ] && grepq "$record" -E '^status[[:space:]]+invalid$' && [ -f "$FLH/$name.protected" ] && [ ! -L "$FLH/$name.protected" ] && cmp -s "$FLH/$name.protected" <(printf 'unchanged\n'); then
        pass "FLP $scenario refused without overwriting fixture file"
    else fail "FLP $scenario rc=$rc record=$record out=$out"; fi
done
flr_case list-path-control
flr_list_dir="$FLR/.git/fast-local/$flr_head.d/control/P1"
mkdir -p "$flr_list_dir/fail-logs"
printf 'scripts/test-fl-a.sh\n' > "$FLH/foreign-list"
ln -s "$FLH/foreign-list" "$flr_list_dir/list" || exit 1
for candidate in "$FLH/foreign-list" "$flr_list_dir/list"; do
    out=$(cd "$FLR" && env SUITE_MANIFEST="$flr_list_dir/manifest" FAIL_LOG_DIR="$flr_list_dir/fail-logs" FL_FIXTURE_SCENARIO=clean FL_FIXTURE_RUNS="$flr_runs" SUITE_JOBS=1 bash scripts/ci/run-shell-tests.sh --only-list "$candidate" . 2>&1); rc=$?
    if [ "$rc" -eq 2 ]; then pass 'FLP fixture rejects an unconfined list'; else fail "FLP unconfined fixture list rc=$rc"; fi
done
flr_saved_runs="$flr_runs"
ln -s "$FLH/foreign-list" "$FLH/foreign.runs" || exit 1
for candidate in "$FLR/scenario" "$FLH/foreign.runs"; do
    flr_runs="$candidate"
    if flr_count_runs >/dev/null; then fail 'FLP unconfined fixture log read'; else pass 'FLP unconfined fixture log refused'; fi
done
flr_runs="$flr_saved_runs"
flr_case complete-unrun; flr_run
flr_header status invalid 'FLC6 completed phase cannot contain unexplained unrun'
flr_header reason manifest-unrun-without-budget 'FLC6 unexplained unrun reason'
flr_case malformed-flake; flr_run
flr_header status invalid 'FLC9 malformed flake evidence invalidates record'
flr_header reason flake-ledger-invalid 'FLC9 malformed flake reason'
flr_case compare-comm-error
flr_scenario=compare
mkdir -p "$FLH/commbin"
fl_real_comm=$(command -v comm)
cat > "$FLH/commbin/comm" <<EOS
#!/usr/bin/env bash
case "\$*" in *fl.head.fail*) exit 2 ;; esac
exec "$fl_real_comm" "\$@"
EOS
chmod +x "$FLH/commbin/comm"
flr_run PATH="$FLH/commbin:$PATH"
flr_row a 'fail[[:space:]]+base-check-invalid' 'FLC4 failed comm cannot soften red'
flr_case snapshot-swap; flr_scenario=reds; flr_run
fl_swap_path=$(awk -F '\t' '$1 ~ /test-.*\.sh$/ && $5!="-" {print $5}' "$flr_rec" | LC_ALL=C sort -u | tail -1)
awk -F '\t' -v OFS='\t' '$1 ~ /test-.*\.sh$/ && $2=="fail" {$2="pass";$3="-"} {print}' "$flr_rec" > "$FLH/swap-record"
fl_swap_hash=$(git hash-object "$FLH/swap-record")
mkdir -p "$FLH/shabin"
fl_real_sha=$(command -v sha256sum || :)
cat > "$FLH/shabin/sha256sum" <<'EOS'
#!/usr/bin/env bash
if [ "$1" = "$FL_SWAP_PATH" ] && [ -f "$FL_SWAP_REPLACEMENT" ]; then
    mv "$FL_SWAP_REPLACEMENT" "$FL_SWAP_RECORD"
fi
if [ -n "$FL_REAL_SHA" ]; then exec "$FL_REAL_SHA" "$@"; fi
exec shasum -a 256 "$@"
EOS
chmod +x "$FLH/shabin/sha256sum"
flr_gate anchor PATH="$FLH/shabin:$PATH" FL_REAL_SHA="$fl_real_sha" FL_SWAP_PATH="$fl_swap_path" FL_SWAP_REPLACEMENT="$FLH/swap-record" FL_SWAP_RECORD="$flr_rec"
flr_gate_expect shadow fail 'FLC3 gate verdict comes from validated snapshot'
if [ ! -e "$FLH/swap-record" ] && [ "$(git hash-object "$flr_rec")" = "$fl_swap_hash" ]; then pass 'FLC3 concurrent replacement actually installed'; else fail 'FLC3 replacement control did not fire'; fi
flr_case race
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=race FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/race-first.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$flr_runs.started" ] || ! kill -0 "$flr_pid" 2>/dev/null; then break; fi
    sleep .1
done
flr_run
wait "$flr_pid"; first_rc=$?
if [ "$first_rc" -eq 0 ] && [ "$rc" -eq 0 ] && [ "$(grep -c '^P1' "$flr_runs")" -eq 1 ] && [ "$(grep -c '^acquire$' "$flr_runs.mutex")" -eq 2 ]; then pass 'FLC1 queued same-key run reloads cache'; else fail "FLC1 same-key run first=$first_rc second=$rc calls=$(flr_count_runs)"; fi
flr_case lock-preserve; flr_scenario=budget; flr_run
flr_before=$(git hash-object "$flr_rec")
(flr_hold_mutex "$FLH/preserve-ready" 5) &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/preserve-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
flr_run
if [ "$rc" -eq 2 ] && [ "$(git hash-object "$flr_rec")" = "$flr_before" ] && grepq "$out" '^FAST-LOCAL RECORD partial lock-wait-expired'; then pass 'FLC1 timeout keeps standing record and reports attempt'; else fail "FLC1 timeout replaced standing record: rc=$rc out=$out"; fi
wait "$flr_holder"
flr_case dirty-wait
(flr_hold_mutex "$FLH/dirty-ready" 0 "$FLH/dirty-release") &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/dirty-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=clean FL_FIXTURE_RUNS="$flr_runs" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/dirty-wait.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -s "$flr_runs.mutex" ] || ! kill -0 "$flr_pid" 2>/dev/null; then break; fi
    sleep .1
done
if [ -e "$FLH/dirty-ready" ] && [ -d "$FLH/mutex/slot-1" ] && [ -s "$flr_runs.mutex" ] && kill -0 "$flr_holder" 2>/dev/null && kill -0 "$flr_pid" 2>/dev/null; then
    touch "$FLR/throwaway"
    pass 'FLC10 tree changed while mutex genuinely held'
else
    fail 'FLC10 contention control did not fire'
fi
touch "$FLH/dirty-release"
wait "$flr_holder"
wait "$flr_pid"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -s "$flr_runs" ]; then pass 'FLC10 dirty tree after mutex wait runs no suite'; else fail "FLC10 dirty tree ran suites: rc=$rc"; fi
rm -f "$FLR/throwaway"

cp "$IS" "$FLI" || exit 1
flr_lw_log="$FLH/lock-wait.log"
flr_lw_is_within_elapsed_jitter() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -le "$2" ] && [ "$1" -ge $(($2 - 10)) ]
}
flr_case lock-wait-default
: > "$flr_lw_log"
flr_run FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
if [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 1800; then pass 'FL-LW1 default unset SUITE_LOCK_WAIT passes 1800 to suite_sem_acquire'; else fail "FL-LW1 unset SUITE_LOCK_WAIT: rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
flr_header lock_wait 1800 'FL-LW1 record lock_wait default 1800'
flr_header deadline 4080 'FL-LW1 record deadline default 4080'
flr_inner() {
    if [ "$rc" -eq 0 ] && [ "$(sort -u "$flr_runs.innerwait")" = "$1" ]; then pass "$2"; else fail "$2: rc=$rc inner waits=$(cat "$flr_runs.innerwait")"; fi
}
flr_inner 120 'FL-IW1 unset SUITE_LOCK_WAIT passes the 120s inner wait to the phase runner'

flr_case lock-wait-override
: > "$flr_lw_log"
flr_run SUITE_LOCK_WAIT=1800 FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
if [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 1800; then pass 'FL-LW2 SUITE_LOCK_WAIT=1800 propagates 1800 into suite_sem_acquire'; else fail "FL-LW2 SUITE_LOCK_WAIT=1800: rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
flr_header lock_wait 1800 'FL-LW2 record lock_wait 1800'
flr_header deadline 5520 'FL-LW2 record deadline covers the 1800s lock wait and three 600s inner waits'
flr_inner 600 'FL-IW2 SUITE_LOCK_WAIT=1800 caps the inner wait at 600'
flr_header P1_cap 1380 'FL-IW2 P1 cap includes the 600s inner wait'

flr_case lock-wait-inner-600
flr_run SUITE_LOCK_WAIT=600
flr_inner 600 'FL-IW3 SUITE_LOCK_WAIT=600 scales the inner wait to 600'
flr_header deadline 4320 'FL-IW3 record deadline adds three scaled inner waits'

flr_case lock-wait-leading-zero
: > "$flr_lw_log"
flr_run SUITE_LOCK_WAIT=01800 FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
if [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 1800; then pass 'FL-LW3 SUITE_LOCK_WAIT=01800 parses as decimal 1800'; else fail "FL-LW3 SUITE_LOCK_WAIT=01800: rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
flr_header deadline 5520 'FL-LW3 record deadline extends to 5520 for leading-zero 01800'

flr_case lock-wait-smaller
: > "$flr_lw_log"
flr_run SUITE_LOCK_WAIT=30 FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
if [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 30; then pass 'FL-LW4 SUITE_LOCK_WAIT=30 propagates 30 into suite_sem_acquire'; else fail "FL-LW4 SUITE_LOCK_WAIT=30: rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
flr_header lock_wait 30 'FL-LW4 record lock_wait 30'
flr_header deadline 2880 'FL-LW4 smaller SUITE_LOCK_WAIT does not shrink deadline below 2880'
flr_inner 30 'FL-IW4 SUITE_LOCK_WAIT=30 passes an inner wait of 30'

for fl_lw_spec in 'empty:' 'zero:0' 'zeros:000' 'neg:-5' 'alpha:abc' 'suffix:1800s' 'overcap:31536001' 'overflow:99999999999999999999'; do
    fl_lw_tag="${fl_lw_spec%%:*}"
    fl_lw_val="${fl_lw_spec#*:}"
    flr_case "lock-wait-bad-$fl_lw_tag"
    : > "$flr_lw_log"
    flr_run SUITE_LOCK_WAIT="$fl_lw_val" FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
    if [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 1800; then pass "FL-LW5 invalid SUITE_LOCK_WAIT ($fl_lw_tag=$fl_lw_val) falls back to 1800"; else fail "FL-LW5 invalid SUITE_LOCK_WAIT ($fl_lw_tag=$fl_lw_val): rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
    flr_header lock_wait 1800 "FL-LW5 record lock_wait 1800 for invalid $fl_lw_tag"
    flr_header deadline 4080 "FL-LW5 record deadline 4080 for invalid $fl_lw_tag"
done

sed 's/^FL_LOCK_WAIT=1800$/FL_LOCK_WAIT=1/' "$IS" > "$FLI" || exit 1
flr_case lock-wait-live
: > "$flr_lw_log"
(flr_hold_mutex "$FLH/lw-live-ready" 3) &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/lw-live-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
flr_run SUITE_LOCK_WAIT=60 FL_FIXTURE_LOCK_WAIT_LOG="$flr_lw_log"
wait "$flr_holder"; flr_holder_rc=$?
if [ -e "$FLH/lw-live-ready" ] && [ "$flr_holder_rc" -eq 0 ] && [ "$rc" -eq 0 ] && flr_lw_is_within_elapsed_jitter "$(cat "$flr_lw_log")" 60; then pass 'FL-LW6 SUITE_LOCK_WAIT=60 waits past 1s default for held mutex and succeeds'; else fail "FL-LW6 live mutex wait with SUITE_LOCK_WAIT=60: rc=$rc got=$(cat "$flr_lw_log") out=$out"; fi
flr_header status complete 'FL-LW6 live wait completes run instead of lock-wait-expired'

flq_t=HIMMEL-; flq_b=himmel-
echo "== fast-local ranked queue and per-attempt lock telemetry =="
FLQ_BAR="$FLH/bar"
mkdir -p "$FLQ_BAR"
flq_tel="$FLH/lock.jsonl"
flq_orig_branch=$(git -C "$FLR" symbolic-ref --short -q HEAD || echo detached)
flq_env=(HIMMEL_TRACK_RANK=4 "HIMMEL_FAST_LOCAL_TELEMETRY=$flq_tel")

flq_lines() { jq -c 'select(.kind=="fast-local-lock")' "$flq_tel" 2>/dev/null; }
flq_expect() {
    local label="$1" outcome="$2" arc="$3" hold="$4" grant="$5" st="$6" rs="$7" want_rc="$8" n json
    n=$(flq_lines | wc -l | tr -d ' ')
    json=$(flq_lines | tail -1)
    if [ "$n" -ne 1 ]; then fail "$label: want exactly one fast-local-lock line, got $n"; return; fi
    if jq -e --arg o "$outcome" --argjson a "$arc" --arg h "$hold" --arg g "$grant" --arg st "$st" --arg rs "$rs" '
        .kind=="fast-local-lock" and .v==1 and .source=="impacted-suites" and .rank==4 and .rank_source=="env"
        and ((.lock_wait_s|type)=="number") and (.lock_wait_s==(.lock_wait_s|floor))
        and .outcome==$o and .acquire_rc==$a and ((.hold_s|type)==$h) and .grant==$g
        and ((.run_status // "null")==$st) and ((.run_reason // "null")==$rs)
        and (.run_id|test("^[0-9]{8}T[0-9]{6}Z-[0-9]+$")) and ((.head|length)>=12)' <<<"$json" >/dev/null; then
        if [ "$rc" = "$want_rc" ]; then pass "$label"; else fail "$label: run exit $rc, want $want_rc"; fi
    else
        fail "$label: line $json"
    fi
}

if grep -q '^suite_sem_acquire_ranked()' "$FLA/scripts/lib/suite-semaphore.sh" \
   && grep -q '^fl_fixture_sem_acquire_ranked()' "$FLA/scripts/lib/suite-semaphore.sh" \
   && [ -f "$FLA/scripts/handover/chief-kit/fill_order.py" ] && [ -f "$FLH/holder.sh" ] \
   && grep -q '^FL_LOCK_WAIT=1$' "$FLI"; then
    pass 'FLQ0 migrated anchor: ranked-entry wrapper, copied fill_order.py, holder driver, 12407 lock-wait line'
else
    fail 'FLQ0 the fixture anchor is not migrated to the ranked entry'
fi

export FLA
flr_case flq1-l; flq_head_l=$flr_head
flr_case flq1-a; flq_head_a=$flr_head
git -C "$FLR" worktree add -q --detach "$FLH/wt-l" "$flq_head_l" || exit 1
git -C "$FLR" worktree add -q --detach "$FLH/wt-a" "$flq_head_a" || exit 1
flr_runs="$FLH/flq1.runs"; : > "$flr_runs"
flq_bg() {
    local tag="$1" wt="$2" head="$3"; shift 3
    (cd "$wt" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$FLH/ledger" FL_FIXTURE_SCENARIO=clean FL_FIXTURE_RUNS="$flr_runs" "$@" bash "$FLI" --fast-local "$flr_base..$head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/$tag.out" 2>&1 &
    flq_pid=$!
}
flq_wait_file() {
    local i
    for (( i=0; i<300; i++ )); do
        [ ! -e "$1" ] || return 0
        sleep .1
    done
    return 1
}
bash "$FLH/holder.sh" H 0 "$FLH/mutex" "$FLH/q1-ready" "$FLH/q1-release" &
flq_holder=$!
flq_wait_file "$FLH/q1-ready" || fail 'FLQ1 holder never took the slot'
flq_bg q1-l "$FLH/wt-l" "$flq_head_l" HIMMEL_TRACK_RANK=9 SUITE_LOCK_WAIT=60 HIMMEL_SUITE_SEM_BARRIER="$FLQ_BAR" HIMMEL_SUITE_SEM_BARRIER_POINTS=enqueued
flq_pid_l=$flq_pid
flq_wait_file "$FLQ_BAR/$flq_pid_l.enqueued.1" || fail 'FLQ1 run L never reached enqueued'
: > "$FLQ_BAR/$flq_pid_l.enqueued.1.go"
printf '1\n' > "$FLQ_BAR/$flq_pid_l.enqueued.open"
flq_bg q1-a "$FLH/wt-a" "$flq_head_a" HIMMEL_TRACK_RANK=0 SUITE_LOCK_WAIT=60 HIMMEL_SUITE_SEM_BARRIER="$FLQ_BAR" HIMMEL_SUITE_SEM_BARRIER_POINTS=enqueued
flq_pid_a=$flq_pid
flq_wait_file "$FLQ_BAR/$flq_pid_a.enqueued.1" || fail 'FLQ1 run A never reached enqueued'
: > "$FLQ_BAR/$flq_pid_a.enqueued.1.go"
printf '1\n' > "$FLQ_BAR/$flq_pid_a.enqueued.open"
flq_ts() { [ "$(find "$FLH/mutex/queue" -maxdepth 1 -name 't.*' 2>/dev/null | wc -l | tr -d ' ')" -ge 2 ]; }
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do flq_ts && break; sleep .1; done
: > "$FLH/q1-release"
wait "$flq_pid_l"; flq_rc_l=$?
wait "$flq_pid_a"; flq_rc_a=$?
wait "$flq_holder"
flq_first=$(awk '$1=="P1"{print $2}' "$flr_runs.heads" 2>/dev/null | sed -n '1p')
flq_second=$(awk '$1=="P1"{print $2}' "$flr_runs.heads" 2>/dev/null | sed -n '2p')
if [ "$flq_rc_l" -eq 0 ] && [ "$flq_rc_a" -eq 0 ] && [ "$flq_first" = "$flq_head_a" ] && [ "$flq_second" = "$flq_head_l" ]; then
    pass 'FLQ1 rank 0 run A executes before rank 9 run L (both rc 0)'
else
    fail "FLQ1 order: rc L=$flq_rc_l A=$flq_rc_a first=$flq_first second=$flq_second (want A=$flq_head_a then L=$flq_head_l)"
fi
git -C "$FLR" worktree remove --force "$FLH/wt-l" 2>/dev/null
git -C "$FLR" worktree remove --force "$FLH/wt-a" 2>/dev/null

fls_heads=()
for fls_i in 1 2 3; do
    flr_case "fls-$fls_i"
    fls_heads+=("$flr_head")
    git -C "$FLR" worktree add -q --detach "$FLH/wt-s$fls_i" "$flr_head" || exit 1
done
FLS_PAR="$FLH/par"; mkdir -p "$FLS_PAR"
flr_runs="$FLH/fls.runs"; : > "$flr_runs"
for fls_i in 1 2 3; do
    flq_bg "fls-$fls_i" "$FLH/wt-s$fls_i" "${fls_heads[fls_i-1]}" HIMMEL_FAST_LOCAL_SLOTS=2 SUITE_LOCK_WAIT=60 FL_FIXTURE_PAR_DIR="$FLS_PAR"
    eval "fls_pid$fls_i=$flq_pid"
done
fls_ok=1; fls_why=""
for fls_i in 1 2 3; do
    fls_p="fls_pid$fls_i"
    wait "${!fls_p}"; fls_rc=$?
    [ "$fls_rc" -eq 0 ] || { fls_ok=0; fls_why="$fls_why run $fls_i rc=$fls_rc last lines: $(tail -n 15 "$FLH/fls-$fls_i.out" 2>&1 | tr '\n' '|')"; }
done
fls_max=$(sort -n "$FLS_PAR/seen" 2>/dev/null | tail -1)
fls_two=$(grep -c '^2$' "$FLS_PAR/seen" 2>/dev/null)
fls_expired=$(cat "$FLH"/fls-?.out 2>/dev/null | grep -c 'lock-wait-expired')
fls_lockdirs=$(cut -f2 "$flr_runs.lockdirs" 2>/dev/null | sort -u | wc -l | tr -d ' ')
fls_runs=$(wc -l < "$flr_runs.lockdirs" 2>/dev/null | tr -d ' ')
if [ "$fls_ok" = 1 ] && [ "$fls_two" -ge 2 ] && [ "$fls_max" = 2 ] && [ "$(wc -l < "$FLS_PAR/seen" | tr -d ' ')" = 3 ]; then
    pass 'FLS1 two slots run two fast-local runs in parallel and the third queues behind them'
else
    fail "FLS1 ok=$fls_ok seen=$(tr '\n' ' ' < "$FLS_PAR/seen" 2>/dev/null)${fls_why:- out=$(cat "$FLH"/fls-?.out 2>/dev/null)}"
fi
if [ "$fls_expired" = 0 ] && [ "$fls_lockdirs" = "$fls_runs" ] && [ "$fls_runs" -ge 3 ]; then
    pass 'FLS2 concurrent slots never expire the lock and each run has its own scan-root lock dir'
else
    fail "FLS2 expired=$fls_expired lockdirs=$fls_lockdirs runs=$fls_runs"
fi
for fls_i in 1 2 3; do git -C "$FLR" worktree remove --force "$FLH/wt-s$fls_i" 2>/dev/null; done

flr_case fls-same
fls_same_head=$flr_head
for fls_i in a b; do
    git -C "$FLR" worktree add -q --detach "$FLH/wt-same-$fls_i" "$fls_same_head" || exit 1
done
FLS_PAR6="$FLH/par6"; mkdir -p "$FLS_PAR6"
flr_runs="$FLH/fls-same.runs"; : > "$flr_runs"
flq_bg fls-same-a "$FLH/wt-same-a" "$fls_same_head" HIMMEL_FAST_LOCAL_SLOTS=2 SUITE_LOCK_WAIT=120 FL_FIXTURE_PAR_DIR="$FLS_PAR6"
fls_pid_a=$flq_pid
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if compgen -G "$FLH/mutex/head-*.lock/pid" >/dev/null || ! kill -0 "$fls_pid_a" 2>/dev/null; then break; fi
    sleep .1
done
fls_a_held=0
if compgen -G "$FLH/mutex/head-*.lock/pid" >/dev/null && kill -0 "$fls_pid_a" 2>/dev/null; then fls_a_held=1; fi
flq_bg fls-same-b "$FLH/wt-same-b" "$fls_same_head" HIMMEL_FAST_LOCAL_SLOTS=2 SUITE_LOCK_WAIT=120 FL_FIXTURE_PAR_DIR="$FLS_PAR6"
fls_pid_b=$flq_pid
wait "$fls_pid_a"; fls_rc_a=$?
wait "$fls_pid_b"; fls_rc_b=$?
fls_p1=$(grep -c '^P1' "$flr_runs")
fls_bad=$(cat "$FLH"/fls-same-?.out | grep -c 'invalid')
fls_rec="$FLR/.git/fast-local/$fls_same_head.tsv"
if [ "$fls_a_held" -eq 1 ] && [ "$fls_rc_a" -eq 0 ] && [ "$fls_rc_b" -eq 0 ] && [ "$fls_p1" -eq 1 ] && [ "$fls_bad" -eq 0 ] \
   && grep -Eq '^status[[:space:]]+complete$' "$fls_rec"; then
    pass 'FLS6 two same-commit runs on two slots serialize: both rc 0, one P1 run, record stays complete'
else
    fail "FLS6 rc a=$fls_rc_a b=$fls_rc_b p1=$fls_p1 invalid=$fls_bad out=$(cat "$FLH"/fls-same-?.out)"
fi
if [ ! -e "$FLH/himmel_tmp/fast-local/${fls_same_head:0:12}/tmp" ] && [ -z "$(find "$FLH/himmel_tmp/fast-local/${fls_same_head:0:12}" -mindepth 1 2>/dev/null)" ]; then
    pass 'FLS6 per-run temp dirs are removed after both runs'
else
    fail "FLS6 leftover: $(find "$FLH/himmel_tmp/fast-local/${fls_same_head:0:12}" -mindepth 1 2>&1)"
fi
for fls_i in a b; do git -C "$FLR" worktree remove --force "$FLH/wt-same-$fls_i" 2>/dev/null; done

flr_case fls-stale
mkdir -p "$FLH/mutex/head-$flr_head.lock"
printf '%s\n' 2147483646 > "$FLH/mutex/head-$flr_head.lock/pid"
flr_run HIMMEL_FAST_LOCAL_SLOTS=2 SUITE_LOCK_WAIT=20
if [ "$rc" -eq 0 ] && [ ! -e "$FLH/mutex/head-$flr_head.lock" ] && [ ! -e "$FLH/mutex/head-$flr_head.lock.reclaim" ]; then
    pass 'FLS8 a head lock left by a dead pid is reclaimed and the run completes'
else
    fail "FLS8 stale head lock: rc=$rc out=$out"
fi

cat > "$FLH/head-lock-race.sh" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
. /dev/stdin <<< "$(sed -n -E '/^fl_head_lock_(stale|acquire)\(\) \{/,/^fl_mutex_acquire\(\) \{/p' "$1" | sed '$d')"
fl_lock_dir="$2"; head_sha=deadbeef; FL_LOCK_WAIT=60
holders="$2/holders"
fl_head_lock_acquire || exit 3
mkdir "$holders/$$" || exit 4
[ "$(ls "$holders" | wc -l | tr -d ' ')" -le 1 ] || : > "$2/violation"
sleep .3
rmdir "$holders/$$"
fl_head_lock_release
EOS
fls_race_bad=0
for fls_trial in 1 2 3 4 5; do
    fls_rd="$FLH/race-$fls_trial"
    mkdir -p "$fls_rd/holders" "$fls_rd/head-deadbeef.lock"
    printf '%s\n' 2147483646 > "$fls_rd/head-deadbeef.lock/pid"
    fls_race_pids=()
    for fls_i in 1 2 3 4 5 6; do
        bash "$FLH/head-lock-race.sh" "$IS" "$fls_rd" &
        fls_race_pids+=($!)
    done
    for fls_p in "${fls_race_pids[@]}"; do wait "$fls_p" || fls_race_bad=1; done
    [ ! -e "$fls_rd/violation" ] || fls_race_bad=1
done
if [ "$fls_race_bad" = 0 ]; then
    pass 'FLS9 six waiters racing a dead-pid head lock never hold it together'
else
    fail 'FLS9 head lock reclaim let two waiters hold it at once'
fi

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/testlib-late-mkdir.sh"
cat > "$FLH/head-lock-late.sh" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
. /dev/stdin <<< "$(sed -n -E '/^fl_head_lock_(stale|acquire)\(\) \{/,/^fl_mutex_release\(\) \{/p' "$1" | sed '$d')"
. /dev/stdin <<< "$(sed -n '/^fl_mutex_release() {/,/^}/p' "$1")"
own_tree_done() { :; }
suite_sem_release() { :; }
fl_fast_local_slots() { echo 1; }
stop() { kill -TERM "$$"; sh -c 'kill -TERM "$PPID"'; }
fl_lock_dir="$2"; head_sha=deadbeef; FL_LOCK_WAIT=4; fl_from_run=1; work="$2/work"; what="$3" contested="${4:-}"
trap ': > "$fl_lock_dir/done"' EXIT
mkdir() {
    command mkdir "$@" || return
    [ "${1##*/}" != "$contested" ] || echo yes >> "$fl_lock_dir/made"
    [ "$what" != stop-folder ] || [ "${1##*/}" != "$contested" ] || stop
    if [ "$what" = gone-folder ] && [ "${1##*/}" = head-deadbeef.lock ] && [ ! -e "$fl_lock_dir/gone" ]; then
        : > "$fl_lock_dir/gone"
        command rmdir "$1"
    fi
}
rmdir() {
    echo "$1" >> "$fl_lock_dir/removed"
    command rmdir "$@"
}
printf() {
    [ "$what" != stop-number ] || stop
    case "$what" in taken-*)
        command rm -rf -- "$fl_lock_dir/head-deadbeef.lock"
        command mkdir "$fl_lock_dir/head-deadbeef.lock"
        case "$what" in
            taken-bare-full) : > "$fl_lock_dir/head-deadbeef.lock/other" ;;
            *) echo "$OTHER" > "$fl_lock_dir/head-deadbeef.lock/pid" ;;
        esac ;;
    esac
    case "$what" in *-full) return 1 ;; esac
    builtin printf "$@"
}
trap() {
    if [ "$what" = stop-clearing ] && [ -z "$1" ] && [ -s "$fl_lock_dir/$contested/pid" ] && [ ! -e "$fl_lock_dir/sent.2" ]; then
        if [ -e "$fl_lock_dir/sent.1" ]; then : > "$fl_lock_dir/sent.2"; else : > "$fl_lock_dir/sent.1"; fi
        stop
    fi
    builtin trap "$@"
}
sleep() {
    [ "$what" != stop-waiting ] || stop
    command sleep "$@"
}
hold() {
    echo in >> "$fl_lock_dir/in"
    for _ in $(seq 200); do
        [ ! -e "$fl_lock_dir/done" ] && [ "$(wc -l < "$fl_lock_dir/in")" -lt 2 ] || return 0
        sleep .1
    done
    echo 'the other caller never came' >> "$fl_lock_dir/in"
}
rm() {
    if [ "$*" = "-rf -- $fl_lock_dir/head-deadbeef.lock" ] && grep -qx 2147483646 "$3/pid"; then
        case "$what" in reclaim) hold ;; killed) kill -KILL "$$"; exit 0 ;; esac
    fi
    command rm "$@"
}
if [ "$what" = stop-slot ]; then
    is_dir="$LIB" base_sha=base fl_rank=9 fl_from_run=''
    . "$LIB/suite-semaphore.sh"
    eval "given_$(declare -f suite_sem_acquire_ranked)"
    suite_sem_acquire_ranked() {
        given_suite_sem_acquire_ranked "$@" || return
        [ -z "$SUITE_SEM_SLOT" ] || echo "$SUITE_SEM_SLOT" > "$fl_lock_dir/given"
        stop
    }
fi
case "$what" in stop-*) fl_mutex_acquire; echo "the stop was lost: $?"; exit 1 ;; esac
rc=0
fl_head_lock_acquire || rc=$?
if [ "$rc" = 75 ]; then exit 0; elif [ "$rc" != 0 ]; then echo "acquire ended with $rc"; exit "$rc"; fi
case "$what" in taken-*) echo 'got the lock' ;; next | gone-folder) : > "$fl_lock_dir/next-got-in" ;; esac
if [ "$what" = lock ]; then
    hold
    [ "$(cat "$fl_lock_dir/head-deadbeef.lock/pid")" = "$$" ] || echo 'lost the lock' >> "$fl_lock_dir/in"
fi
fl_head_lock_release
EOS
for fls_what in lock reclaim; do
    for fls_mode in once late; do
        fls_rd="$FLH/late-$fls_what-$fls_mode"
        mkdir -p "$fls_rd"
        fls_name='head-deadbeef.lock'
        if [ "$fls_what" = reclaim ]; then
            mkdir "$fls_rd/$fls_name"
            printf '%s\n' 2147483646 > "$fls_rd/$fls_name/pid"
            fls_name="$fls_name.reclaim"
        fi
        late_mkdir "$fls_rd/bin" "$fls_name" "$fls_mode" || fail "FLS10 $fls_what, $fls_mode: stand-in mkdir"
        fls_race_pids=()
        for fls_i in 1 2; do
            PATH="$fls_rd/bin:$PATH" bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" "$fls_what" "$fls_name" > "$fls_rd/out.$fls_i" 2>&1 &
            fls_race_pids+=($!)
        done
        fls_broke=0
        for fls_p in "${fls_race_pids[@]}"; do wait "$fls_p" || fls_broke=$((fls_broke + 1)); done
        fls_made=$(grep -c yes "$fls_rd/made")
        if [ "$fls_broke" = 0 ] && { [ "$fls_mode" = once ] || [ "$fls_made" -ge 2 ]; }; then
            pass "FLS10 $fls_what, $fls_mode mkdir: the race took place"
        else
            fail "FLS10 $fls_what, $fls_mode mkdir: no race: mkdir said yes $fls_made times, $fls_broke callers broke"
        fi
        fls_in=$(grep -c . "$fls_rd/in" 2>/dev/null) || fls_in=0
        fls_met=$(find "$fls_rd/bin" -name 'looked.*' | grep -c .)
        if [ "$fls_in" = 1 ] && [ "$fls_met" = 2 ]; then
            pass "FLS10 $fls_what, $fls_mode mkdir: one of two gets in"
        else
            fail "FLS10 $fls_what, $fls_mode mkdir: $fls_in got in, want 1; $fls_met met; $(cat "$fls_rd"/out.?)"
        fi
        if compgen -G "$fls_rd/head-*" >/dev/null; then fail "FLS10 $fls_what, $fls_mode mkdir: left $(ls -A "$fls_rd")"; else pass "FLS10 $fls_what, $fls_mode mkdir: nothing is left behind"; fi
    done
done
fls_rd="$FLH/late-left"
mkdir -p "$fls_rd/head-deadbeef.lock"
printf '%s\n' 2147483646 > "$fls_rd/head-deadbeef.lock/pid"
bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" killed > "$fls_rd.out" 2>&1
fls_left=no; [ ! -d "$fls_rd/head-deadbeef.lock.reclaim" ] || fls_left=yes
find "$fls_rd/head-deadbeef.lock.reclaim" -exec touch -t 202001010000 {} +
bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" none >> "$fls_rd.out" 2>&1
if [ "$fls_left" = yes ] && ! compgen -G "$fls_rd/head-*" >/dev/null; then
    pass 'FLS10 a clean-up guard left by a killed run is cleared once it is old'
else
    fail "FLS10 left guard: made=$fls_left left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
fi

fls_rd="$FLH/late-paused"
mkdir -p "$fls_rd/head-deadbeef.lock.reclaim" "$fls_rd/head-deadbeef.lock"
printf '%s\n' 2147483646 > "$fls_rd/head-deadbeef.lock/pid"
printf '%s\n' "$$" > "$fls_rd/head-deadbeef.lock.reclaim/pid"
find "$fls_rd/head-deadbeef.lock.reclaim" -exec touch -t 202001010000 {} +
bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" none > "$fls_rd.out" 2>&1; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$fls_rd/head-deadbeef.lock.reclaim/pid" 2>/dev/null)" = "$$" ] && [ -d "$fls_rd/head-deadbeef.lock" ]; then
    pass 'FLS10 an old clean-up guard whose run is still alive stays'
else
    fail "FLS10 paused guard: rc=$rc left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
fi
for fls_what in taken-full taken-bare-full taken-late own-full; do
    fls_rd="$FLH/$fls_what"
    mkdir -p "$fls_rd"
    OTHER=$$ bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" "$fls_what" > "$fls_rd.out" 2>&1; rc=$?
    case "$fls_what" in
        taken-full) fls_want="2 $$"; fls_label='a number that cannot be written does not remove the lock another run has taken meanwhile' ;;
        taken-late) fls_want="0 $$"; fls_label='a number written into a lock that is gone is no lock, and the next one stays' ;;
        taken-bare-full) fls_want='2 '; fls_label='a number that cannot be written does not remove a lock another run has made and not numbered yet' ;;
        own-full) fls_want='2 '; fls_label='the lock of a run that could not write its number is cleared by the next one once it is old' ;;
    esac
    fls_got="$rc $(cat "$fls_rd/head-deadbeef.lock/pid" 2>/dev/null)"
    case "$fls_what" in
        taken-bare-full) [ -e "$fls_rd/head-deadbeef.lock/other" ] || fls_got="$fls_got, the lock of the other run is gone" ;;
        own-full)
            if [ -d "$fls_rd/head-deadbeef.lock" ]; then find "$fls_rd/head-deadbeef.lock" -exec touch -t 202001010000 {} +; else fls_got="$fls_got, its lock was gone at once"; fi
            bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" next >> "$fls_rd.out" 2>&1
            if [ ! -e "$fls_rd/next-got-in" ] || compgen -G "$fls_rd/head-*" >/dev/null; then fls_got="$fls_got, the next run did not get in"; fi ;;
    esac
    if [ "$fls_got" = "$fls_want" ] && ! grep -q 'got the lock' "$fls_rd.out"; then pass "FLS10 $fls_label"; else fail "FLS10 $fls_what: $fls_got, want $fls_want; left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"; fi
done
fls_rd="$FLH/gone-folder"
mkdir -p "$fls_rd"
bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" gone-folder > "$fls_rd.out" 2>&1; rc=$?
if [ "$rc" = 0 ] && [ -e "$fls_rd/gone" ] && [ -e "$fls_rd/next-got-in" ] && [ ! -e "$fls_rd/removed" ]; then
    pass 'FLS10 a run whose folder is gone before it writes its number removes no folder and tries again'
else
    fail "FLS10 gone-folder: rc=$rc removed=$(cat "$fls_rd/removed" 2>/dev/null) left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
fi
fls_rd="$FLH/stop-slot"
mkdir -p "$fls_rd"
env -u HIMMEL_SUITE_SLOT_HELD LIB="$REPO_ROOT/scripts/lib" bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" stop-slot > "$fls_rd.out" 2>&1; rc=$?
fls_slot=$(cat "$fls_rd/given" 2>/dev/null)
if [ "$rc" = 143 ] && [ -n "$fls_slot" ] && [ ! -e "$fls_slot" ] && ! compgen -G "$fls_rd/head-*" >/dev/null; then
    pass 'FLS10 TERM right after the slot is given leaves neither the slot nor the lock'
else
    fail "FLS10 stop-slot: rc=$rc slot=$fls_slot left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
fi

for fls_name in head-deadbeef.lock head-deadbeef.lock.reclaim; do
    for fls_what in stop-folder stop-number stop-clearing; do
        [ "$fls_name $fls_what" != 'head-deadbeef.lock stop-clearing' ] || continue
        fls_rd="$FLH/$fls_what-$fls_name"
        mkdir -p "$fls_rd"
        case "$fls_name" in *.reclaim) mkdir "$fls_rd/head-deadbeef.lock"; printf '%s\n' 2147483646 > "$fls_rd/head-deadbeef.lock/pid" ;; esac
        bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" "$fls_what" "$fls_name" > "$fls_rd.out" 2>&1; rc=$?
        if [ "$rc" = 143 ] && [ ! -e "$fls_rd/$fls_name" ]; then
            pass "FLS10 $fls_what: TERM in that step for $fls_name leaves nothing of it behind"
        else
            fail "FLS10 $fls_what: rc=$rc left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
        fi
    done
done
for fls_number in "$$" ''; do
    fls_rd="$FLH/stop-waiting-${fls_number:-none}"
    mkdir -p "$fls_rd/head-deadbeef.lock"
    [ -z "$fls_number" ] || printf '%s\n' "$fls_number" > "$fls_rd/head-deadbeef.lock/pid"
    bash "$FLH/head-lock-late.sh" "$IS" "$fls_rd" stop-waiting > "$fls_rd.out" 2>&1; rc=$?
    if [ "$rc" = 143 ] && [ -d "$fls_rd/head-deadbeef.lock" ] && [ "$(cat "$fls_rd/head-deadbeef.lock/pid" 2>/dev/null)" = "$fls_number" ]; then
        pass "FLS10 TERM while another caller has the lock (number: ${fls_number:-not written yet}) leaves it alone"
    else
        fail "FLS10 stop-waiting (number: ${fls_number:-none}): rc=$rc left=$(ls -A "$fls_rd") $(cat "$fls_rd.out")"
    fi
done

flr_case fls-term
(flr_hold_mutex "$FLH/term-ready" 0 "$FLH/term-release") &
fls_term_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/term-ready" ] || ! kill -0 "$fls_term_holder" 2>/dev/null; then break; fi
    sleep .1
done
flr_runs="$FLH/fls-term.runs"; : > "$flr_runs"
flq_bg fls-term "$FLR" "$flr_head" SUITE_LOCK_WAIT=600
fls_term_pid=$flq_pid
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if compgen -G "$FLH/mutex/head-*.lock/pid" >/dev/null || ! kill -0 "$fls_term_pid" 2>/dev/null; then break; fi
    sleep .1
done
fls_term_ready=0
if compgen -G "$FLH/mutex/head-*.lock/pid" >/dev/null && kill -0 "$fls_term_pid" 2>/dev/null; then fls_term_ready=1; fi
fls_term_sent=1
if [ "$fls_term_ready" -eq 1 ]; then kill -TERM "$fls_term_pid" && fls_term_sent=0; fi
wait "$fls_term_pid" 2>/dev/null; fls_term_rc=$?
: > "$FLH/term-release"
wait "$fls_term_holder"
if [ "$fls_term_ready" -eq 1 ] && [ "$fls_term_sent" -eq 0 ] && [ "$fls_term_rc" -eq 143 ] && ! compgen -G "$FLH/mutex/head-*.lock" >/dev/null; then
    pass 'FLS10 TERM while waiting for a slot leaves no head lock behind'
else
    fail "FLS10 ready=$fls_term_ready sent=$fls_term_sent rc=$fls_term_rc leftover=$(ls "$FLH/mutex")"
fi

if compgen -G "$FLH/himmel_tmp/impacted-suites.*" >/dev/null; then
    fail "FLS11 work dir leaked after TERM during the slot wait: $(ls -d "$FLH"/himmel_tmp/impacted-suites.* 2>&1)"
else
    pass 'FLS11 work dir removed after TERM during the slot wait'
fi
rm -rf -- "$FLH/mutex"
echo "== fast-local slot count =="
fls_slots() {
    (cd "$FLH" && HIMMEL_TEST_FIXTURE="${FLS_FIX:-0}" HIMMEL_FAST_LOCAL_SLOTS="${FLS_ENV:-}" PATH="$FLH/nproc-bin:$PATH" bash -c 'eval "$(sed -n "/^fl_cpus() {/,/^fl_mutex_acquire() {/p" "$1" | sed "\$d")"; fl_fast_local_slots' _ "$IS")
}
mkdir -p "$FLH/nproc-bin"
for fls_cpus in 1 8 15 16 32 64; do
    printf '#!/usr/bin/env bash\necho %s\n' "$fls_cpus" > "$FLH/nproc-bin/nproc"
    chmod +x "$FLH/nproc-bin/nproc"
    case "$fls_cpus" in 1|8|15) fls_want=1 ;; *) fls_want=2 ;; esac
    fls_got=$(FLS_FIX=0 FLS_ENV='' fls_slots)
    if [ "$fls_got" = "$fls_want" ]; then pass "FLS3 $fls_cpus cpus -> $fls_want slots"; else fail "FLS3 $fls_cpus cpus: got '$fls_got' want $fls_want"; fi
done
fls_got=$(FLS_FIX=0 FLS_ENV=3 fls_slots)
if [ "$fls_got" = 3 ]; then pass 'FLS4 HIMMEL_FAST_LOCAL_SLOTS overrides cpu scaling'; else fail "FLS4 got '$fls_got'"; fi
fls_got=$(FLS_FIX=0 FLS_ENV=0 fls_slots)
if [ "$fls_got" = 2 ]; then pass 'FLS4 invalid HIMMEL_FAST_LOCAL_SLOTS=0 falls back to cpu scaling'; else fail "FLS4 zero got '$fls_got'"; fi
fls_got=$(FLS_FIX=1 FLS_ENV='' fls_slots)
if [ "$fls_got" = 1 ]; then pass 'FLS5 fixture mode defaults to one slot'; else fail "FLS5 got '$fls_got'"; fi
fls_got=$(FLS_FIX=1 FLS_ENV=2 fls_slots)
if [ "$fls_got" = 2 ]; then pass 'FLS5 fixture mode honours an explicit slot count'; else fail "FLS5 explicit got '$fls_got'"; fi
for fls_big in 17 99 4611686018427387904; do
    fls_got=$(FLS_FIX=0 FLS_ENV="$fls_big" fls_slots)
    if [ "$fls_got" = 16 ]; then pass "FLS7 HIMMEL_FAST_LOCAL_SLOTS=$fls_big clamps to 16"; else fail "FLS7 $fls_big got '$fls_got'"; fi
done

flq_hdr_keys() { awk '/^scripts\//{exit} {print $1}' "$1" | LC_ALL=C sort | tr '\n' ' '; }
flr_case flq2-run; : > "$flq_tel"
flr_run "${flq_env[@]}"
flq_expect 'FLQ2 normal run' run 0 number uncontended complete - 0
flq_run_id=$(awk '$1=="run_id"{print $2}' "$flr_rec")
if [ -n "$flq_run_id" ] && [ "$(flq_lines | jq -r .run_id)" = "$flq_run_id" ]; then pass 'FLQ2 normal run: run_id is the run record run_id'; else fail "FLQ2 run_id mismatch record=$flq_run_id line=$(flq_lines)"; fi
flq_hdr_run=$(flq_hdr_keys "$flr_rec")
flq_q6_ok=1
[ -z "$(find "$FLH/mutex/queue" -maxdepth 1 \( -name 't.*' -o -name '.tomb.*' \) 2>/dev/null)" ] || flq_q6_ok=0
grep -Eq '^[0-9]+ ' "$FLH/mutex/queue/streak" 2>/dev/null || flq_q6_ok=0
if [ "$flq_q6_ok" -eq 1 ]; then pass 'FLQ6 a normal run leaves no ticket or tomb and a well-formed streak'; else fail 'FLQ6 normal run left queue state'; fi
: > "$flq_tel"
flr_run "${flq_env[@]}"
flq_expect 'FLQ2 no-todo reuse' reused 0 number uncontended null null 0

flr_case flq2-expired; flr_scenario=budget; flr_run
flr_before=$(git hash-object "$flr_rec")
(flr_hold_mutex "$FLH/q-exp-ready" 6) &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/q-exp-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
: > "$flq_tel"
flr_run "${flq_env[@]}" SUITE_LOCK_WAIT=1
flq_expect 'FLQ2 lock-preserve expired attempt' expired 75 null expired null null 2
if [ "$(git hash-object "$flr_rec")" = "$flr_before" ]; then pass 'FLQ2 expired attempt keeps the standing record'; else fail 'FLQ2 expired attempt replaced the standing record'; fi
wait "$flr_holder"
flq_q6_ok=1
[ -z "$(find "$FLH/mutex/queue" -maxdepth 1 \( -name 't.*' -o -name '.tomb.*' \) 2>/dev/null)" ] || flq_q6_ok=0
if [ "$flq_q6_ok" -eq 1 ]; then pass 'FLQ6 an expired attempt leaves no ticket or tomb'; else fail 'FLQ6 expired attempt left a ticket'; fi

flr_case flq2-lockfile; : > "$FLH/lockfile"; : > "$flq_tel"
out=$(cd "$FLR" && env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO="$flr_scenario" FL_FIXTURE_RUNS="$flr_runs" "${flq_env[@]}" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/lockfile" 2>&1); rc=$?
flq_expect 'FLQ2 --lock-dir naming a regular file' mutex-error 2 null error null null 2

flr_case flq2-survivor
flq_survivor_pid=''
sleep 60 & flq_survivor_pid=$!
printf '%s\n' "$flq_survivor_pid" > "$FLH/mutex/interrupted.tsv"
: > "$flq_tel"
flr_run "${flq_env[@]}"
flq_expect 'FLQ2 survivor refusal' survivors 0 number uncontended null null 2
if grepq "$out" 'interrupted-survivors' || grepq "$record" -E '^reason[[:space:]]+interrupted-survivors$'; then pass 'FLQ5 a live survivor refuses the ranked run with interrupted-survivors'; else fail "FLQ5 survivor not refused: rc=$rc out=$out"; fi
if [ -z "$(find "$FLH/mutex/queue" -maxdepth 1 -name 't.*' 2>/dev/null)" ] && [ ! -d "$FLH/mutex/slot-1" ]; then pass 'FLQ5 the refused run leaves no ticket and no slot'; else fail 'FLQ5 refused run left a ticket or slot'; fi
kill -KILL "$flq_survivor_pid" 2>/dev/null; wait "$flq_survivor_pid" 2>/dev/null
rm -f "$FLH/mutex/interrupted.tsv"

flr_case flq2-dirty
(flr_hold_mutex "$FLH/q-dirty-ready" 0 "$FLH/q-dirty-release") &
flr_holder=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$FLH/q-dirty-ready" ] || ! kill -0 "$flr_holder" 2>/dev/null; then break; fi
    sleep .1
done
: > "$flq_tel"
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=clean FL_FIXTURE_RUNS="$flr_runs" "${flq_env[@]}" SUITE_LOCK_WAIT=30 bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/q-dirty.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -s "$flr_runs.mutex" ] && [ -d "$FLH/mutex/queue" ] && [ -n "$(find "$FLH/mutex/queue" -maxdepth 1 -name 't.*' 2>/dev/null)" ]; then break; fi
    kill -0 "$flr_pid" 2>/dev/null || break
    sleep .1
done
touch "$FLR/throwaway"
touch "$FLH/q-dirty-release"
wait "$flr_holder"
wait "$flr_pid"; rc=$?
rm -f "$FLR/throwaway"
flq_expect 'FLQ2 dirty tree after acquire' dirty 0 number uncontended null null 2

flr_case flq2-setup
mkdir -p "$FLH/himmel_tmp/fast-local"
rm -rf "$FLH/himmel_tmp/fast-local/${flr_head:0:12}"
: > "$FLH/himmel_tmp/fast-local/${flr_head:0:12}"
: > "$flq_tel"
flr_run "${flq_env[@]}"
flq_expect 'FLQ2 setup error under the EXIT trap (the head temp dir is a regular file)' setup-error 0 number uncontended null null 2
rm -f "$FLH/himmel_tmp/fast-local/${flr_head:0:12}/tmp"

flr_case flq2-interrupt
: > "$flq_tel"
(cd "$FLR" && exec env HOME="$FLH" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 FL_FIXTURE_SCENARIO=interrupt FL_FIXTURE_RUNS="$flr_runs" "${flq_env[@]}" bash "$FLI" --fast-local "$flr_base..$flr_head" --state-dir "$FLH/state" --lock-dir "$FLH/mutex") > "$FLH/q-int.out" 2>&1 &
flr_pid=$!
for (( flr_wait=0; flr_wait<100; flr_wait++ )); do
    if [ -e "$flr_runs.started" ] || ! kill -0 "$flr_pid" 2>/dev/null; then break; fi
    sleep .1
done
if [ -e "$flr_runs.started" ]; then kill -TERM "$flr_pid"; fi
wait "$flr_pid"; rc=$?
flq_expect 'FLQ2 interrupt' interrupted 0 number uncontended null null 130

flr_case flq2-telok; : > "$flq_tel"
flr_run "${flq_env[@]}"
flq_out_ok=$out; flq_rc_ok=$rc
flr_case flq2-teldir; mkdir -p "$FLH/teldir"
flr_run HIMMEL_TRACK_RANK=4 "HIMMEL_FAST_LOCAL_TELEMETRY=$FLH/teldir"
flq_norm() { sed -E 's/[0-9a-f]{12,40}/H/g; s/[0-9]{8}T[0-9]{6}Z(-[0-9]+)?/T/g; s/flq2-[a-z]+/C/g; s/[0-9]+s/Ns/g' <<<"$1"; }
if [ "$rc" -eq "$flq_rc_ok" ] && [ "$(flq_norm "$out")" = "$(flq_norm "$flq_out_ok")" ] && [ -d "$FLH/teldir" ] && [ -z "$(ls -A "$FLH/teldir")" ]; then
    pass 'FLQ2 a directory telemetry path writes nothing and leaves the run unchanged'
else
    fail "FLQ2 directory telemetry path changed the run: rc=$rc want $flq_rc_ok out=$out ok=$flq_out_ok"
fi
flq_hdr_dir=$(flq_hdr_keys "$flr_rec")
if [ "$flq_hdr_dir" = "$flq_hdr_run" ] && [ -n "$flq_hdr_run" ]; then pass 'FLQ2 the record header key set is unchanged by lock telemetry'; else fail "FLQ2 record header keys differ: [$flq_hdr_dir] vs [$flq_hdr_run]"; fi
flr_case flq2-quiet; rm -f "$FLH/state/fast-local-gate.jsonl"
flr_run
if [ "$rc" -eq 0 ] && [ ! -e "$FLH/state/fast-local-gate.jsonl" ]; then pass 'FLQ2 a fixture run without the override writes no telemetry'; else fail "FLQ2 fixture run wrote telemetry rc=$rc"; fi

flq_rec_tool="$FLH/mkrec.py"
cat > "$flq_rec_tool" <<'EOS'
import hashlib, importlib.util, json, sys
spec = importlib.util.spec_from_file_location('fill_order', sys.argv[1])
fo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fo)
cand = json.loads(sys.argv[3])
rec = {'rev': 1, 'prev': '', 'confirm': fo.confirm_code(0, cand), 'at': '2026-12-07T00:00:00Z', 'by': 'fixture',
       'decision': 1, 'words': 'w', 'yes': 'y', 'plan': cand['plan'], 'overlay': cand['overlay']}
text = json.dumps(rec, sort_keys=True)
with open(sys.argv[2], 'w') as fh:
    fh.write(text + '\n')
    if len(sys.argv) > 4:
        fh.write(sys.argv[4] + '\n')
EOS
flq_mkrec() { python3 -I "$flq_rec_tool" "$FLA/scripts/handover/chief-kit/fill_order.py" "$@"; }
flq_plan='{"plan":{"buckets":[{"id":"b0","title":"zero","waves":[["'"$flq_t"'100"]]},{"id":"b1","title":"one","waves":[["'"$flq_t"'901"]]}]},"overlay":null}'
flq_overlay='{"plan":{"buckets":[{"id":"b0","title":"zero","waves":[["'"$flq_t"'100"]]}]},"overlay":{"kind":"hotfix","title":"fix","opened":"2026-12-07","buckets":[{"id":"ov","title":"over","waves":[["'"$flq_t"'901"]]}]}}'
flq_other='{"plan":{"buckets":[{"id":"b0","title":"zero","waves":[["'"$flq_t"'100"]]}]},"overlay":null}'
flq_rank_case() {
    local label="$1" branch="$2" want="$3" src="$4" n json; shift 4
    if [ "$branch" != - ]; then git -C "$FLR" checkout -q -B "$branch"; fi
    flr_case "flq3-${label// /-}"
    : > "$flq_tel"
    flr_run "HIMMEL_FAST_LOCAL_TELEMETRY=$flq_tel" "$@"
    n=$(flq_lines | wc -l | tr -d ' ')
    json=$(flq_lines | tail -1)
    if [ "$n" -eq 1 ] && [ "$(jq -r .rank <<<"$json")" = "$want" ] && [ "$(jq -r .rank_source <<<"$json")" = "$src" ]; then
        pass "FLQ3 $label: rank $want ($src)"
    else
        fail "FLQ3 $label: want rank $want ($src), got lines=$n $json"
    fi
}
flq_rank_case 'env digit' - 3 env HIMMEL_TRACK_RANK=3
flq_rank_case 'env invalid' - 9 default HIMMEL_TRACK_RANK=x
if [ "$(grep -c '^WARN fast-local: HIMMEL_TRACK_RANK=x' <<<"$out")" -eq 1 ]; then pass 'FLQ3 an invalid HIMMEL_TRACK_RANK warns once'; else fail "FLQ3 invalid rank warning: $out"; fi
flq_mkrec "$FLH/fo-plan.jsonl" "$flq_plan"
flq_rank_case 'lower-case branch key in plan bucket 1' fix/"${flq_b}"901-x 2 fill-order "FL_RANK_RECORD=$FLH/fo-plan.jsonl"
flq_mkrec "$FLH/fo-overlay.jsonl" "$flq_overlay"
flq_rank_case 'key in the overlay' fix/"${flq_b}"901-x 0 fill-order "FL_RANK_RECORD=$FLH/fo-overlay.jsonl"
flq_mkrec "$FLH/fo-other.jsonl" "$flq_other"
flq_rank_case 'key not listed' fix/"${flq_b}"901-x 9 fill-order "FL_RANK_RECORD=$FLH/fo-other.jsonl"
flq_mkrec "$FLH/fo-stale.jsonl" "$flq_plan" 'this second line is corrupt'
flq_rank_case 'stale record, line 1 decides' fix/"${flq_b}"901-x 2 fill-order "FL_RANK_RECORD=$FLH/fo-stale.jsonl"
printf 'not a revision\n' > "$FLH/fo-bad.jsonl"
flq_rank_case 'record line 1 is not a revision' fix/"${flq_b}"901-x 9 default "FL_RANK_RECORD=$FLH/fo-bad.jsonl"
flq_rank_case 'branch with no key' feature/no-key-here 9 default "FL_RANK_RECORD=$FLH/fo-plan.jsonl"
mkdir -p "$FLH/handover-root"
flq_rank_case 'fixture mode never reads the live record' fix/"${flq_b}"901-x 9 default "HANDOVER_DIR=$FLH/handover-root"
git -C "$FLR" checkout -q "$flq_orig_branch" 2>/dev/null || git -C "$FLR" checkout -q --detach

flr_case flq4-queue-fault
mv "$FLH/mutex/queue" "$FLH/mutex/queue.keep"
: > "$FLH/mutex/queue"
: > "$flq_tel"
flr_run "${flq_env[@]}"
rm -f "$FLH/mutex/queue"
mv "$FLH/mutex/queue.keep" "$FLH/mutex/queue"
if [ "$rc" -eq 0 ] && [ "$(grep -c 'queue unavailable' <<<"$out")" -eq 1 ] && [ "$(flq_lines | jq -r '.grant + " " + .outcome')" = 'fallback run' ]; then
    pass 'FLQ4 an unusable queue falls back: run completes, one warning, grant fallback'
else
    fail "FLQ4 queue fault: rc=$rc out=$out line=$(flq_lines)"
fi

fi

if _part a; then
dm_head="$(git -C "$FX" rev-parse HEAD)"
dm_c="$FX/.git/dm-candidates"
dm_t="$FX/.git/dm-targets"
dm_run() { ( cd "$FX" && bash "$IS" --direct-match "$dm_head" --candidates "$dm_c" --targets "$dm_t" 2>/dev/null ); }
printf '%s\n' scripts/test-uninstall.sh scripts/test-other.sh scripts/test-installer.sh scripts/test-wrapper.sh > "$dm_c"
printf '%s\n' scripts/machine-setup/uninstall-plugins.sh > "$dm_t"
out="$(dm_run)"
if [ "$out" = "$(printf 'scripts/test-uninstall.sh\tscripts/machine-setup/uninstall-plugins.sh')" ]; then pass "DM1 --direct-match prints candidate<TAB>target for the one direct reference"; else fail "DM1: $out"; fi
if ! grepq "$out" 'test-wrapper\.sh'; then pass "DM2 no closure: a caller of a caller is not paired"; else fail "DM2: wrapper paired: $out"; fi
printf '%s\n' scripts/machine-setup/uninstall-plugins.sh > "$dm_c"
out="$(dm_run)"
if [ -z "$out" ]; then pass "DM3 a candidate never pairs with itself"; else fail "DM3: $out"; fi
printf '%s\n' scripts/test-stem-ext.sh scripts/test-stem-longer.sh scripts/test-stem-dotted.sh > "$dm_c"
printf '%s\n' scripts/hooks/block-foo-guard.sh > "$dm_t"
out="$(dm_run)"
if [ "$out" = "$(printf 'scripts/test-stem-ext.sh\tscripts/hooks/block-foo-guard.sh')" ]; then pass "DM4 the bare-stem rule pairs the exact stem, not a longer or dotted one"; else fail "DM4: $out"; fi
printf '%s\n' scripts/test-absent.sh scripts/test-uninstall.sh > "$dm_c"
printf '%s\n' scripts/machine-setup/uninstall-plugins.sh > "$dm_t"
out="$(dm_run)"
if [ "$out" = "$(printf 'scripts/test-uninstall.sh\tscripts/machine-setup/uninstall-plugins.sh')" ]; then pass "DM5 a candidate absent at the commit is skipped"; else fail "DM5: $out"; fi
printf '' > "$dm_c"
out="$(dm_run)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "DM6 an empty candidate list prints nothing"; else fail "DM6: rc=$rc out=$out"; fi
( cd "$FX" && bash "$IS" --direct-match "$dm_head" --candidates "$dm_c" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "DM7 --direct-match without --targets is refused"; else fail "DM7: rc=$rc"; fi
( cd "$FX" && bash "$IS" --plan --direct-match "$dm_head" --candidates "$dm_c" --targets "$dm_t" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "DM8 --direct-match cannot combine with --plan"; else fail "DM8: rc=$rc"; fi
mkdir -p "$FX/scripts/strict"
printf 'echo lib\n' > "$FX/scripts/strict/lib-tool.sh"
printf 'notes\n' > "$FX/scripts/strict/notes.md"
printf '#!/usr/bin/env bash\nbash "$HERE/lib-tool.sh"\n' > "$FX/scripts/strict/call-path.sh"
printf '#!/usr/bin/env bash\necho lib-tool.sh is the helper\n' > "$FX/scripts/strict/mention.sh"
printf '#!/usr/bin/env bash\n# see /lib-tool.sh later\n' > "$FX/scripts/strict/comment.sh"
printf '#!/usr/bin/env bash\n. lib-tool.sh\n' > "$FX/scripts/strict/source-bare.sh"
printf '#!/usr/bin/env bash\ncat notes.md\n' > "$FX/scripts/strict/doc-bare.sh"
printf '#!/usr/bin/env bash\ncat strict/notes.md\n' > "$FX/scripts/strict/doc-qualified.sh"
git -C "$FX" add scripts/strict
git -C "$FX" -c user.name=t -c user.email=t@e commit -q -m strict-fixture
dm_head="$(git -C "$FX" rev-parse HEAD)"
printf '%s\n' scripts/strict/call-path.sh scripts/strict/mention.sh scripts/strict/comment.sh scripts/strict/source-bare.sh scripts/strict/doc-bare.sh scripts/strict/doc-qualified.sh > "$dm_c"
printf '%s\n' scripts/strict/lib-tool.sh scripts/strict/notes.md > "$dm_t"
out="$( cd "$FX" && bash "$IS" --direct-match "$dm_head" --candidates "$dm_c" --targets "$dm_t" --strict 2>/dev/null | LC_ALL=C sort )"
want="$(printf 'scripts/strict/call-path.sh\tscripts/strict/lib-tool.sh\nscripts/strict/doc-qualified.sh\tscripts/strict/notes.md\nscripts/strict/source-bare.sh\tscripts/strict/lib-tool.sh')"
if [ "$out" = "$want" ]; then pass "DM9 --strict pairs a path or source reference and a qualified doc, not a bare mention, a comment or a bare doc name"; else fail "DM9: $out"; fi
out="$( cd "$FX" && bash "$IS" --direct-match "$dm_head" --candidates "$dm_c" --targets "$dm_t" 2>/dev/null | LC_ALL=C sort )"
if grepq "$out" 'mention\.sh'; then pass "DM10 without --strict the bare mention still pairs"; else fail "DM10: $out"; fi
( cd "$FX" && bash "$IS" --strict --plan "$dm_head~1..$dm_head" >/dev/null 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "DM11 --strict outside --direct-match is refused"; else fail "DM11: rc=$rc"; fi

fi

if _part b; then
esc_fn="$(sed -n '/^ere_escape() {$/,/^}$/p' "$IS")"
esc_cases=('.' '[' $'\\' '*' '^' '$' '+' '?' '(' ')' '{' '}' '|' ']' '-' '/' ' ' $'\t' 'h'$'\xc3\xa9''llo '$'\xe2\x98\x83' '' 'a.b[c]\d*e^f$g+h?i(j)k{l}m|n' '\\.' 'scripts/lib/a+b-c.sh')
esc_bad=""
esc_n=0
if [ -n "$esc_fn" ]; then
    eval "$esc_fn"
    for esc_in in "${esc_cases[@]}"; do
        esc_n=$((esc_n + 1))
        esc_want="$(printf '%s' "$esc_in" | LC_ALL=C sed 's/[.[\*^$+?(){}|]/\\&/g')"
        esc_got="$(export LC_ALL=C; ere_escape "$esc_in"; printf '%s' "$REPLY")"
        [ "$esc_got" = "$esc_want" ] || esc_bad="$esc_bad [$esc_in -> $esc_got, want $esc_want]"
    done
fi
if [ -n "$esc_fn" ] && [ -z "$esc_bad" ]; then pass "esc-oracle ere_escape equals the sed escape on all $esc_n adversarial needles"; else fail "esc-oracle: ere_escape ${esc_fn:+defined, }mismatches:${esc_bad:- (function not found)}"; fi

NH="$(fixture_mktemp_dir)" || exit 1
NHS="$(fixture_mktemp_dir)" || exit 1
rm -rf "$FLN"
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX" "$FLR" "$FLH" "$FLA" "$NH" "$NHS"' EXIT
(
    fixture_enter_git_init_dir "$NH" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
nh_mk() { mkdir -p "$NH/$(dirname "$1")"; printf '%s\n' "${2:-# $1}" > "$NH/$1"; }
nh_mk scripts/lib/nh-lib.sh
nh_mk scripts/test-nh-caller.sh 'bash "$d/lib/nh-lib.sh"'
nh_mk scripts/test-nh-own.sh
nh_mk scripts/test-nh-other.sh
nh_mk scripts/observability/test-exit-codes.sh
nh_mk scripts/observability/exit-codes.json '{}'
nh_mk scripts/observability/test-ledgers-registry.sh
nh_mk scripts/cr/test-cr-guarded-closure.sh
nh_mk scripts/guardrails/test-lint-fail-open.sh
nh_mk scripts/lanes/nh-scan.sh
nh_mk scripts/nh-ledger.sh 'echo x'
mkdir -p "$NH/scripts/ci"
[ ! -f "$TI_MANIFEST" ] || cp "$TI_MANIFEST" "$NH/scripts/ci/tree-invariant-suites.txt"
git -C "$NH" add -A
git -C "$NH" commit -q -m "chore: base"
printf '# changed\n' | tee -a "$NH/scripts/lib/nh-lib.sh" "$NH/scripts/test-nh-own.sh" "$NH/scripts/observability/exit-codes.json" "$NH/scripts/lanes/nh-scan.sh" > /dev/null
printf '%s\n' 'out="$HOME/.himmel/nh/x.jsonl"' >> "$NH/scripts/nh-ledger.sh"
git -C "$NH" add -A
git -C "$NH" commit -q -m "fix: change the fixture files"
nh_range="$(git -C "$NH" rev-parse HEAD~1)..$(git -C "$NH" rev-parse HEAD)"
NH_LOG="$NHS/log"
export NH_LOG
nh_shim_bad=""
for nh_tool in sed grep git; do
    nh_real="$(command -v "$nh_tool")"
    if [ -z "$nh_real" ] \
        || ! printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %s "$*" >> "$NH_LOG"\nexec "%s" "$@"\n' "$nh_tool" "$nh_real" > "$NHS/$nh_tool" \
        || ! chmod +x "$NHS/$nh_tool" || [ ! -x "$NHS/$nh_tool" ]; then
        nh_shim_bad="$nh_shim_bad $nh_tool"
    fi
done
if [ -z "$nh_shim_bad" ]; then pass "no-helper-at-sites logging shims for sed, grep and git are written and executable"; else fail "no-helper-at-sites logging shims not usable:$nh_shim_bad"; fi
nh_run() { ( cd "$NH" && PATH="$NHS:$PATH" bash "$IS" "$@" 2>/dev/null ); }
nh_count_sed() { grep -c -F 'sed s/[.[\*^$+?(){}|]/\\&/g' "$NH_LOG"; }
nh_count_fxq() { grep -c '^grep -Fxq ' "$NH_LOG"; }

: > "$NH_LOG"
nh_list="$(nh_run "$nh_range")"
nh_list_sed="$(nh_count_sed)"; nh_list_fxq="$(nh_count_fxq)"
nh_want="scripts/cr/test-cr-guarded-closure.sh scripts/guardrails/test-lint-fail-open.sh scripts/observability/test-exit-codes.sh scripts/observability/test-ledgers-registry.sh scripts/test-nh-caller.sh scripts/test-nh-own.sh"
if [ "$(printf '%s' "$nh_list" | tr '\n' ' ' | sed 's/ $//')" = "$nh_want" ]; then pass "no-helper-at-sites listing run reaches every membership site (own suite, tree invariant, closure, scan root, content rule, needle)"; else fail "no-helper-at-sites listing run selected: $nh_list"; fi
if [ "$nh_list_sed" -eq 0 ] && [ "$nh_list_fxq" -eq 0 ]; then pass "no-helper-at-sites listing mode starts no escape sed and no grep -Fxq"; else fail "no-helper-at-sites listing mode: escape sed=$nh_list_sed grep -Fxq=$nh_list_fxq"; fi

printf '%s\n' scripts/lib/nh-lib.sh scripts/lanes/nh-scan.sh scripts/not-in-tree.sh > "$NHS/paths.txt"
: > "$NH_LOG"
nh_paths="$(nh_run --paths-file "$NHS/paths.txt" "$nh_range")"; nh_paths_rc=$?
nh_paths_sed="$(nh_count_sed)"; nh_paths_fxq="$(nh_count_fxq)"
nh_paths_want="$(printf '%s\t%s\n' scripts/lib/nh-lib.sh scripts/cr/test-cr-guarded-closure.sh scripts/lib/nh-lib.sh scripts/test-nh-caller.sh scripts/lanes/nh-scan.sh scripts/cr/test-cr-guarded-closure.sh scripts/lanes/nh-scan.sh scripts/guardrails/test-lint-fail-open.sh scripts/not-in-tree.sh scripts/cr/test-cr-guarded-closure.sh)"
if [ "$nh_paths_rc" -eq 0 ] && [ "$nh_paths" = "$nh_paths_want" ]; then pass "no-helper-at-sites --paths run answers all three queries, the absent path included, with rc0"; else fail "no-helper-at-sites --paths run rc=$nh_paths_rc: $nh_paths"; fi
if [ "$nh_paths_sed" -eq 0 ] && [ "$nh_paths_fxq" -eq 0 ]; then pass "no-helper-at-sites --paths mode starts no escape sed and no grep -Fxq"; else fail "no-helper-at-sites --paths mode: escape sed=$nh_paths_sed grep -Fxq=$nh_paths_fxq"; fi

printf '%s\n' scripts/test-nh-caller.sh scripts/test-nh-other.sh > "$NHS/red.txt"
: > "$NH_LOG"
nh_miss="$(nh_run --selector-miss "$nh_range" --red-file "$NHS/red.txt")"; nh_miss_rc=$?
nh_miss_sed="$(nh_count_sed)"; nh_miss_fxq="$(nh_count_fxq)"
nh_miss_want="$(printf 'selector-miss: scripts/test-nh-other.sh %s\n' scripts/lanes/nh-scan.sh scripts/lib/nh-lib.sh scripts/nh-ledger.sh scripts/observability/exit-codes.json scripts/test-nh-own.sh)"
if [ "$nh_miss_rc" -eq 1 ] && [ "$nh_miss" = "$nh_miss_want" ]; then pass "no-helper-at-sites selector-miss run reports the unselected red suite against all five changed files with rc1"; else fail "no-helper-at-sites selector-miss run rc=$nh_miss_rc: $nh_miss"; fi
if [ "$nh_miss_sed" -eq 0 ] && [ "$nh_miss_fxq" -eq 0 ]; then pass "no-helper-at-sites selector-miss mode starts no escape sed and no grep -Fxq"; else fail "no-helper-at-sites selector-miss mode: escape sed=$nh_miss_sed grep -Fxq=$nh_miss_fxq"; fi

: > "$NH_LOG"
nh_check_err="$(printf '' | ( cd "$NH" && PATH="$NHS:$PATH" bash "$IS" --check "$nh_range" 2>&1 >/dev/null ))"; nh_check_rc=$?
nh_git_report="$(awk '$1 == "git" { i = 2; while (i <= NF && ($i == "-C" || $i == "-c")) i += 2; while (i <= NF && substr($i, 1, 1) == "-") i++; c[$i]++; n++ } END { top = ""; max = 0; for (k in c) if (c[k] > max) { max = c[k]; top = k } printf "total=%d top=%s:%d%s", n, top, max, (n > 0 && 2 * max > n) ? " EXCEEDS-HALF" : "" }' "$NH_LOG")"
if [ "$nh_check_rc" -eq 1 ] && grepq "$nh_check_err" -F 'scripts/test-nh-caller.sh' && grepq "$nh_git_report" -E '^total=[1-9][0-9]* top=[a-z-]+:[1-9]'; then pass "check-git-count --check git starts by subcommand: $nh_git_report"; else fail "check-git-count: rc=$nh_check_rc report=$nh_git_report err=$nh_check_err"; fi

NB="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$FX" "$TV" "$TC" "$LX" "$LT" "$LS" "$FLX" "$FLR" "$FLH" "$FLA" "$NH" "$NHS" "$NB"' EXIT
(
    fixture_enter_git_init_dir "$NB" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
nb_bin=$'scripts/test-\xff.sh'
mkdir -p "$NB/scripts"
nb_skip=""
nb_setup_bad=""
printf '# probe\n' > "$NB/scripts/nb-probe.sh" && [ -f "$NB/scripts/nb-probe.sh" ] || nb_setup_bad=1
{ [ "$(LC_ALL=C.UTF-8; export LC_ALL; locale charmap)" = UTF-8 ]; } 2>/dev/null || nb_skip="no C.UTF-8 locale"
if [ -z "$nb_skip" ] && [ -z "$nb_setup_bad" ]; then
    { printf '# selector: tree-scan\n' > "$NB/$nb_bin" && [ -f "$NB/$nb_bin" ]; } 2>/dev/null || nb_skip="the filesystem cannot hold a non-UTF-8 name"
fi
if [ -n "$nb_setup_bad" ]; then
    fail "tree-scan non-UTF-8 name: the fixture directory is not writable"
elif [ -n "$nb_skip" ]; then
    pass "tree-scan non-UTF-8 name row not applicable here: $nb_skip"
else
    printf '# base\n' > "$NB/scripts/nb-base.sh"
    git -C "$NB" add -A
    git -C "$NB" commit -q -m "chore: base"
    printf '# new\n' > "$NB/scripts/nb-new.sh"
    git -C "$NB" add -A
    git -C "$NB" commit -q -m "feat: add a file"
    nb_range="$(git -C "$NB" rev-parse HEAD~1)..$(git -C "$NB" rev-parse HEAD)"
    { nb_out="$( cd "$NB" && { LC_ALL=C.UTF-8; export LC_ALL; bash "$IS" "$nb_range"; } )"; } 2>/dev/null; nb_rc=$?
    if [ "$nb_rc" -eq 0 ] && [ "$nb_out" = "$nb_bin" ]; then pass "tree-scan keeps a non-UTF-8 tracked suite name under a UTF-8 locale"; else fail "tree-scan non-UTF-8 name rc=$nb_rc: $(printf '%s' "$nb_out" | od -c | head -3)"; fi
fi

fi

if _part a; then
# shellcheck source=scripts/lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
mkf scripts/test-scratch-probe.sh 'printf "%s\n%s\n%s\n" "$TMPDIR" "$TMP" "$TEMP" > "$PROBE_OUT"; : > "$TMPDIR/marker" || exit 97; exit "${PROBE_RC:-0}"'
rs_root="$(himmel_tmp_root)" || rs_root=""
# shellcheck source=scripts/lib/own-tree.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/own-tree.sh"
rs_probe() {
    local label="$1" want="$2" rc v a="" b="" c=""
    shift 2
    rm -f "$FX/probe-out"
    ( cd "$FX" && env "$@" PROBE_OUT="$FX/probe-out" PROBE_RC="$want" bash "$IS" --run scripts/test-scratch-probe.sh >/dev/null 2>&1 ); rc=$?
    if [ "$rc" -eq "$want" ]; then pass "--run scratch ($label): suite exit $want propagates"; else fail "--run scratch ($label): rc=$rc, wanted $want"; fi
    { read -r a; read -r b; read -r c; } < "$FX/probe-out" 2>/dev/null
    for v in "$a" "$b" "$c"; do
        case "$v" in
            "$rs_root"/run.*) ;;
            *) fail "--run scratch ($label): child scratch '$v' is not under ${rs_root}/run.*"; return ;;
        esac
    done
    if [ "$a" = "$b" ] && [ "$b" = "$c" ]; then pass "--run scratch ($label): TMPDIR=TMP=TEMP sit in one dir under the disk root"; else fail "--run scratch ($label): TMPDIR/TMP/TEMP differ: $a $b $c"; fi
    if [ "$want" -ne 0 ] && command -v own_tree_is >/dev/null 2>&1 && own_tree_is "$a"; then
        pass "--run scratch ($label): a red run's file tree stays"; rm -rf "$a"
    elif [ ! -e "$a" ]; then pass "--run scratch ($label): the per-run dir is gone on exit"; else fail "--run scratch ($label): $a left behind"; rm -rf "$a"; fi
}
if [ -z "$rs_root" ]; then
    fail "--run scratch: no disk temp root on this host"
else
    rs_probe "TMPDIR unset" 0 -u TMPDIR
    rs_ram="$(findmnt -n -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
    [ -n "$rs_ram" ] || rs_ram="$(mount 2>/dev/null | sed -n 's/^.* on \(\/.*\) type tmpfs (.*$/\1/p' | head -n 1)"
    if [ -n "$rs_ram" ]; then
        rs_probe "RAM TMPDIR, nonzero" 7 TMPDIR="$rs_ram"
    elif [ "$(uname -s)" = Linux ]; then
        fail "--run scratch: Linux always has a tmpfs mount, but neither findmnt nor mount showed one"
    else
        echo "SKIP: no tmpfs mount found on this host, the RAM TMPDIR case does not apply"
    fi
    rm -f "$FX/probe-out"
    rs_out="$( cd "$FX" && env HIMMEL_TMP_ROOT=rel/tmp PROBE_OUT="$FX/probe-out" PROBE_RC=0 bash "$IS" --run scripts/test-scratch-probe.sh 2>&1 )"; rc=$?
    if [ "$rc" -eq 2 ] && grepq "$rs_out" 'no usable disk temp root' && [ ! -e "$FX/probe-out" ] && [ ! -e "$FX/rel" ]; then pass "--run scratch: a refused HIMMEL_TMP_ROOT fails closed with rc 2 and runs nothing"; else fail "--run scratch refused root: rc=$rc out=$rs_out"; fi
    rs_outer="$(himmel_tmp_mkdir run)" || rs_outer=""
    if [ -z "$rs_outer" ]; then
        fail "--run scratch: cannot make the nested outer run dir"
    else
        rs_saved="$rs_root"; rs_root="$rs_outer"
        rs_probe "nested in a run.* dir" 0 TMPDIR="$rs_outer" HIMMEL_TMP_ROOT="$rs_outer"
        rs_root="$rs_saved"
        if [ -d "$rs_outer" ] && [ -z "$(ls -A "$rs_outer")" ]; then pass "--run scratch: a nested run leaves the outer run dir intact and empty"; else fail "--run scratch: the outer run dir was removed or holds leftovers"; fi
        rm -rf "$rs_outer"
    fi
fi
mkf scripts/test-replace-env.sh '[ -z "${GIT_NO_REPLACE_OBJECTS+set}" ]'
if ( cd "$FX" && bash "$IS" --run scripts/test-replace-env.sh >/dev/null 2>&1 ); then pass "14067 a suite that --run starts reads replacement objects as git does by default"; else fail "14067 --run handed GIT_NO_REPLACE_OBJECTS to the suite it started"; fi
fi

if _part b; then

PX="$(fixture_mktemp_dir)" || exit 1
rm -rf "$FLX" "$FLR" "$FLH" "$FLA" "$NH" "$NHS" "$NB"
trap 'rm -rf "$FX" "$PX"' EXIT
pxf() { mkdir -p "$PX/$(dirname "$1")"; printf '%s\n' "$2" > "$PX/$1"; }
(
    fixture_enter_git_init_dir "$PX" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
pxf scripts/tools/targ.sh '# target'
pxf scripts/lib/prose.sh $'ADVISORY=\'internal PR - no trigger (ruling; node scripts/tools/targ.sh reviews locally)\'\n. "$other"'
pxf scripts/test-prose.sh 'bash "$d/lib/prose.sh"'
pxf scripts/lib/r1.sh $'lib="$d/tools/targ.sh"\nsource "$lib"'
pxf scripts/test-r1.sh 'bash "$d/lib/r1.sh"'
pxf scripts/lib/r2.sh $'lib="$d/tools/targ.sh"\n. "$other"\nbash "$lib"'
pxf scripts/test-r2.sh 'bash "$d/lib/r2.sh"'
pxf scripts/lib/r3.sh $'local a=1 lib="$d/tools/targ.sh"\n. "$lib"'
pxf scripts/test-r3.sh 'bash "$d/lib/r3.sh"'
pxf scripts/lib/r4.sh $'tg="$d/tools/targ.sh"\nbash -c \'. "$1"\' _ "$tg"\n. "$other"'
pxf scripts/test-r4.sh 'bash "$d/lib/r4.sh"'
pxf scripts/tools/dif '# short target'
pxf scripts/lib/r5.sh $'local a=1 lib="$d/tools/dif"\n. "$lib"'
pxf scripts/test-r5.sh 'bash "$d/lib/r5.sh"'
git -C "$PX" add -A
git -C "$PX" commit -q -m "chore: base"
pxf scripts/tools/targ.sh $'# target\n# changed'
pxf scripts/tools/dif $'# short target\n# changed'
git -C "$PX" add -A
git -C "$PX" commit -q -m "fix: change targ"
px_range="$(git -C "$PX" rev-parse HEAD~1)..$(git -C "$PX" rev-parse HEAD)"
px_is() { ( cd "$PX" && HOME="$PX/home" HIMMEL_SUITES_LOCAL=0 HIMMEL_IMPACTED_MEMO=1 bash "$IS" "$@" 2>/dev/null ); }
px_out=$(px_is "$px_range" --shell)
if ! grepq "$px_out" -Fx scripts/test-prose.sh; then pass "12916 a prose message assignment naming the target is no source edge"; else fail "12916 prose assignment over-selected: $px_out"; fi
for px_n in r1 r3 r4 r5; do
    if grepq "$px_out" -Fx "scripts/test-$px_n.sh"; then pass "12916 real variable-source edge kept ($px_n)"; else fail "12916 real edge dropped ($px_n): $px_out"; fi
done
if grepq "$px_out" -Fx scripts/test-r2.sh; then pass "12916 a variable that is sourced elsewhere and executed keeps its edge (r2)"; else fail "12916 exec edge dropped (r2): $px_out"; fi

px_git_common="$(git -C "$PX" rev-parse --git-common-dir)"; case "$px_git_common" in /*) ;; *) px_git_common="$PX/$px_git_common" ;; esac
px_memo="$px_git_common/impacted-memo"
rm -rf "$px_memo"
px_a=$(px_is "$px_range" --shell)
px_n1=$(find "$px_memo" -maxdepth 1 -type f 2>/dev/null | wc -l | tr -d ' ')
px_b=$(px_is "$px_range" --shell)
if [ "$px_a" = "$px_b" ] && [ "$px_n1" = 1 ] && [ "$(find "$px_memo" -maxdepth 1 -type f | wc -l | tr -d ' ')" = 1 ]; then pass "12916 --shell listing is memoised once (hit gives the same bytes)"; else fail "12916 memo miss/hit: n1=$px_n1"; fi
px_c=$(px_is "$px_range")
if [ "$(find "$px_memo" -maxdepth 1 -type f | wc -l | tr -d ' ')" = 2 ]; then pass "12916 plain and --shell are separate memo entries"; else fail "12916 plain/--shell share an entry"; fi
printf 'scripts/tools/targ.sh\n' > "$FX/px-paths.txt"
px_is "$px_range" --paths-file "$FX/px-paths.txt" > /dev/null || fail "12916 --paths-file run failed"
if [ "$(find "$px_memo" -maxdepth 1 -type f | wc -l | tr -d ' ')" = 2 ]; then pass "12916 --paths-file never writes the memo"; else fail "12916 --paths-file wrote a memo entry"; fi
px_rec="$(find "$px_memo" -maxdepth 1 -type f | head -n 1)"
printf 'POISONED\n' > "$px_rec"
px_d=$(px_is "$px_range" --shell); px_e=$(px_is "$px_range")
if { [ "$px_d" = "$px_a" ] && [ "$px_e" = "$px_c" ]; } && ! grepq "$px_d$px_e" POISONED; then pass "12916 a corrupt memo entry is recomputed cleanly"; else fail "12916 corrupt memo trusted: $px_d / $px_e"; fi
for px_f in "$px_memo"/*; do head -c 40 "$px_f" > "$px_f.cut" && mv "$px_f.cut" "$px_f"; done
px_d=$(px_is "$px_range" --shell); px_e=$(px_is "$px_range")
if [ "$px_d" = "$px_a" ] && [ "$px_e" = "$px_c" ]; then pass "12916 a truncated memo entry is recomputed cleanly"; else fail "12916 truncated memo trusted: $px_d / $px_e"; fi
px_ent="$(find "$px_memo" -maxdepth 1 -type f | head -n 1)"
pxf scripts/lib/pv.sh $'MSG=\'tell node scripts/tools/targ.sh reviews locally\'\nprintf -v run "%s" "$MSG"\neval "$run"\n. "$other"'
pxf scripts/test-pv.sh 'bash "$d/lib/pv.sh"'
pxf scripts/lib/cs.sh $'CMD=\'tell bash scripts/tools/targ.sh check all\'\nprintf \'%s\\n\' "$($CMD)"\n. "$other"'
pxf scripts/test-cs.sh 'bash "$d/lib/cs.sh"'
pxf scripts/lib/lr.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlog_and_run $CMD\n. "$other"'
pxf scripts/test-lr.sh 'bash "$d/lib/lr.sh"'
pxf scripts/lib/lg.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlog_info "Starting"; log_and_run $CMD\n. "$other"'
pxf scripts/test-lg.sh 'bash "$d/lib/lg.sh"'
pxf scripts/lib/nq.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlocal -nr runner=CMD\n. "$other"'
pxf scripts/test-nq.sh 'bash "$d/lib/nq.sh"'
pxf scripts/lib/ex.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nexport CMD\n. "$other"'
pxf scripts/test-ex.sh 'bash "$d/lib/ex.sh"'
pxf scripts/lib/ex2.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nexport MY_CMD\n. "$other"'
pxf scripts/test-ex2.sh 'bash "$d/lib/ex2.sh"'
pxf scripts/lib/nqq.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlocal -n runner="CMD"\n. "$other"'
pxf scripts/test-nqq.sh 'bash "$d/lib/nqq.sh"'
pxf scripts/lib/rd.sh $'MSG=\'Review scripts/tools/targ.sh before you run it again\'\nprintf \'%s\\n\' "$MSG" >&2\n. "$other"'
pxf scripts/test-rd.sh 'bash "$d/lib/rd.sh"'
pxf scripts/lib/nb.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlocal -n runner=BACKUP_CMD\n. "$other"'
pxf scripts/test-nb.sh 'bash "$d/lib/nb.sh"'
pxf scripts/lib/nr.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\nlocal -n runner=CMD\n. "$other"'
pxf scripts/test-nr.sh 'bash "$d/lib/nr.sh"'
pxf scripts/lib/ep.sh $'CMD=\'tell scripts/tools/targ.sh check all\'\necho "$CMD"; $CMD\n. "$other"'
pxf scripts/test-ep.sh 'bash "$d/lib/ep.sh"'
pxf scripts/lib/semi.sh $'mode=ci;lib="$d/tools/dif"\n. "$lib"'
pxf scripts/test-semi.sh 'bash "$d/lib/semi.sh"'
pxf scripts/lib/dt.sh $'MSG=\'Review scripts/tools/targ.sh locally\'\nprintf \'%s: %s\\n\' "$(date)" "$MSG"\n. "$other"'
pxf scripts/test-dt.sh 'bash "$d/lib/dt.sh"'
pxf scripts/lib/two.sh $'local lib="$d/tools/dif" other="$d/tools/unrelated"\n. "$other"'
pxf scripts/test-two.sh 'bash "$d/lib/two.sh"'
git -C "$PX" add -A; git -C "$PX" commit -q -m "chore: printf -v transfer"
pxf scripts/tools/targ.sh $'# target\n# changed\n# pv'
pxf scripts/tools/dif $'# short target\n# changed\n# pv'
git -C "$PX" add -A; git -C "$PX" commit -q -m "fix: change targ for pv"
px_pv_range="$(git -C "$PX" rev-parse HEAD~1)..$(git -C "$PX" rev-parse HEAD)"
px_pv=$(px_is "$px_pv_range" --shell)
if grepq "$px_pv" -Fx scripts/test-cs.sh; then pass "12916 a prose-shaped command run through a command substitution keeps its edge"; else fail "12916 command substitution use dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-ep.sh; then pass "12916 a printed variable that is also run after a separator keeps its edge"; else fail "12916 command-position use dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-lr.sh; then pass "12916 a command-running log helper is not display-only"; else fail "12916 log_and_run use dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-lg.sh; then pass "12916 a display helper beside a command-running one keeps the edge"; else fail "12916 mixed log line dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-nqq.sh; then pass "12916 a quoted nameref target keeps the edge"; else fail "12916 quoted nameref dropped: $px_pv"; fi
if ! grepq "$px_pv" -Fx scripts/test-rd.sh; then pass "12916 a message printed to stderr is still prose"; else fail "12916 stderr redirect kept a prose edge: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-ex.sh; then pass "12916 a bare export of a prose variable keeps its edge"; else fail "12916 bare export dropped: $px_pv"; fi
if ! grepq "$px_pv" -Fx scripts/test-ex2.sh; then pass "12916 an export of a differently named variable is not an edge"; else fail "12916 export boundary widened: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-nq.sh; then pass "12916 a combined -nr nameref flag keeps the edge"; else fail "12916 -nr nameref dropped: $px_pv"; fi
if ! grepq "$px_pv" -Fx scripts/test-nb.sh; then pass "12916 a nameref to a differently named variable is not an edge"; else fail "12916 nameref boundary widened: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-nr.sh; then pass "12916 a nameref alias of a prose variable keeps its edge"; else fail "12916 nameref alias dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-semi.sh; then pass "12916 a semicolon-separated assignment keeps its short-name edge"; else fail "12916 semicolon assignment dropped: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-dt.sh; then pass "12916 a message printed on a line with a command substitution keeps its edge"; else fail "12916 command-substitution line dropped: $px_pv"; fi
if ! grepq "$px_pv" -Fx scripts/test-two.sh; then pass "12916 a second variable on the line does not widen the short-name scan"; else fail "12916 second variable widened the scan: $px_pv"; fi
if grepq "$px_pv" -Fx scripts/test-pv.sh; then pass "12916 a prose value moved on by printf -v keeps its edge"; else fail "12916 printf -v transfer dropped: $px_pv"; fi
px_sent=$'scripts/test-sentinel.sh\n'
px_sum=$(printf 'dropped 0\n%s' "$px_sent" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d ' ' -f 1)
printf 'impacted-memo v1\nlines 1\nsha256 %s\ndropped 0\n---\n%s' "$px_sum" "$px_sent" > "$px_ent"
px_hit1=$(px_is "$px_range" --shell) || fail "12916 cached --shell listing failed"; px_hit2=$(px_is "$px_range") || fail "12916 cached plain listing failed"
if grepq "$px_hit1"$'\n'"$px_hit2" -Fx scripts/test-sentinel.sh; then pass "12916 a valid memo entry is served, not recomputed"; else fail "12916 memo hit recomputed instead of served"; fi
rm -f "$px_ent"
if [ -z "$(find "$px_memo" -maxdepth 1 -name '.tmp.*')" ]; then pass "12916 no temp file is left in the memo directory"; else fail "12916 memo temp file left behind"; fi
px_p0=$(px_is --plan "$px_range" | sort)
px_p1=$(cd "$PX" && HIMMEL_SUITES_LOCAL=1 HOME="$PX/home" HIMMEL_IMPACTED_MEMO=1 bash "$IS" --plan "$px_range" 2>/dev/null | sort)
px_p2=$(px_is --plan "$px_range" | sort)
if grepq "$px_p1" 'HIMMEL_SUITES_LOCAL=1' && ! grepq "$px_p2" 'HIMMEL_SUITES_LOCAL=1' && [ "$px_p0" = "$px_p2" ]; then pass "12916 a HIMMEL_SUITES_LOCAL flip does not poison the memo (plan output is not cached)"; else fail "12916 plan poisoned: $px_p1 / $px_p2"; fi
pxf scripts/tools/targ.sh $'# target\n# changed\n# again'
git -C "$PX" add -A; git -C "$PX" commit -q -m "fix: change targ again" || fail "12916 fixture commit failed"
px_range2="$(git -C "$PX" rev-parse HEAD~2)..$(git -C "$PX" rev-parse HEAD)"
px_n2=$(find "$px_memo" -maxdepth 1 -type f | wc -l | tr -d ' ')
px_f=$(px_is "$px_range2" --shell)
if [ "$(find "$px_memo" -maxdepth 1 -type f | wc -l | tr -d ' ')" -gt "$px_n2" ]; then pass "12916 a different head keys a new memo entry"; else fail "12916 head not in memo key"; fi

rm -rf "$px_memo"
px_old=$(git -C "$PX" rev-parse "${px_range#*..}:scripts/lib/r1.sh")
px_new=$(printf 'true\n' | git -C "$PX" hash-object -w --stdin)
git -C "$PX" replace "$px_old" "$px_new" || fail "14067 cannot set up the replacement object"
px_under=$(unset GIT_NO_REPLACE_OBJECTS; px_is "$px_range" --shell)
git -C "$PX" replace -d "$px_old" >/dev/null || fail "14067 cannot remove the replacement object"
px_gone=$(unset GIT_NO_REPLACE_OBJECTS; px_is "$px_range" --shell)
if grepq "$px_under" -Fx scripts/test-r1.sh; then pass "14067 a replacement object does not change the list"; else fail "14067 the list followed a replacement object: $px_under"; fi
if grepq "$px_gone" -Fx scripts/test-r1.sh; then pass "14067 the list stands after the replacement object is removed"; else fail "14067 a list made under a replacement object was served later: $px_gone"; fi

MT="$(fixture_mktemp_dir)" || exit 1
(
    fixture_enter_git_init_dir "$MT" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
)
MT_SUITE=scripts/evidence/test-mutate-targets.sh
mt_mk() { mkdir -p "$MT/$(dirname "$1")"; printf '%s\n' "${2:-# $1}" > "$MT/$1"; }
mt_mk "$MT_SUITE" '# fixture: names no scanned file'
mt_mk scripts/evidence/drivers/himmel/1.sh $'# evidence: x\n# verify: fix\n# mutate: scripts/tools/targ.sh:2\necho x'
mt_mk scripts/evidence/drivers/himmel/2.sh $'# evidence: x\n# verify: fix\n# mutate: scripts/tools/textt.sh::echo target: a, b\necho x'
mt_mk scripts/evidence/drivers/himmel/3.sh $'# evidence: x\n# verify: fix\n# mutate: scripts/tools/old.sh:2\necho x'
mt_mk scripts/tools/targ.sh $'# t\necho target'
mt_mk scripts/tools/textt.sh $'# t\necho target: a, b'
mt_mk scripts/tools/old.sh $'# t\necho renamed target'
mt_mk scripts/tools/other.sh $'# t\necho other'
git -C "$MT" add -A
git -C "$MT" commit -q -m "chore: base"
mt_commit() {
    git -C "$MT" add -A || return 1
    git -C "$MT" commit -q -m "fix: $1" || return 1
    mt_range="$(git -C "$MT" rev-parse HEAD~1)..$(git -C "$MT" rev-parse HEAD)"
}
mt_change() { printf '# changed\n' >> "$MT/$1" && mt_commit "change $1"; }
mt_is() { ( cd "$MT" && bash "$IS" "$@" 2>/dev/null ); }

mt_change scripts/tools/targ.sh
out="$(mt_is "$mt_range")"
if grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: plain selects test-mutate-targets.sh for a line-form target edit"; else fail "mutate target: plain: $out"; fi
mt_shim="$MT/.git/shim"
mkdir -p "$mt_shim"
printf '%s\n' '#!/bin/sh' 'if [ "$1" = -v ] && [ "$2" = "^$" ]; then exit 2; fi' 'exec /usr/bin/grep "$@"' > "$mt_shim/grep"
chmod +x "$mt_shim/grep"
mt_err="$( cd "$MT" && PATH="$mt_shim:$PATH" bash "$IS" "$mt_range" 2>&1 >/dev/null )"
mt_rc=0
( cd "$MT" && PATH="$mt_shim:$PATH" bash "$IS" "$mt_range" >/dev/null 2>&1 ) || mt_rc=$?
if [ "$mt_rc" -eq 2 ] && grepq "$mt_err" -F "listing the mutation target paths failed"; then pass "mutate target: a failing path-list stage stops with io_fail, not an empty list"; else fail "mutate target: path-list failure: rc=$mt_rc err=$mt_err"; fi
out="$(mt_is "$mt_range" --shell)"
if grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: --shell selects test-mutate-targets.sh"; else fail "mutate target: --shell: $out"; fi
printf '%s\n' scripts/tools/targ.sh > "$MT/mt-paths.txt"
out="$( cd "$MT" && bash "$IS" --paths-file "$MT/mt-paths.txt" "$mt_range" 2>/dev/null )"
if grepq "$out" -Fx "scripts/tools/targ.sh	$MT_SUITE"; then pass "mutate target: --paths-file pairs the target with test-mutate-targets.sh"; else fail "mutate target: --paths-file: $out"; fi
mt_change scripts/tools/textt.sh
out="$(mt_is "$mt_range")"
if grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: a text-form target whose text holds a comma and a colon is read by its path"; else fail "mutate target: text form: $out"; fi
git -C "$MT" mv scripts/tools/old.sh scripts/tools/new.sh && mt_commit "rename old.sh"
out="$(mt_is "$mt_range")"
if grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: rename old name selects test-mutate-targets.sh"; else fail "mutate target: rename old name: $out"; fi
mt_change scripts/evidence/drivers/himmel/1.sh
out="$(mt_is "$mt_range")"
if grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: driver edited selects test-mutate-targets.sh"; else fail "mutate target: driver edited: $out"; fi
mt_change scripts/tools/other.sh
out="$(mt_is "$mt_range")"
if ! grepq "$out" -Fx "$MT_SUITE"; then pass "mutate target: unrelated file not selected"; else fail "mutate target: unrelated file: $out"; fi
rm -rf "$MT"
fi

if _part a; then
LL="$(fixture_mktemp_dir)" || exit 1
(
    fixture_enter_git_init_dir "$LL" || exit 1
    git init -q
    git config user.email t@e
    git config user.name t
    mkdir -p scripts
    echo '# t' > scripts/many-target.sh
    i=0
    while [ "$i" -lt 50 ]; do
        i=$((i + 1))
        echo 'bash "$d/many-target.sh"' > "scripts/test-many-$i.sh"
    done
    git add -A && git commit -q -m base
    echo '# x' >> scripts/many-target.sh
    git commit -q -am change
) || fail "long listing: fixture setup failed"
ll_hint='bash scripts/cr/impacted-suites.sh --plan HEAD~1..HEAD'
ll_run() { ( cd "$LL" && bash "$IS" "$@" 'HEAD~1..HEAD' 2>"$LL/.err" > "$LL/.out" ); ll_rc=$?; }
ll_run
if [ "$ll_rc" -eq 0 ] && [ "$(wc -l < "$LL/.out" | tr -d ' ')" = 50 ] && ! grep -q 'suites listed' "$LL/.err"; then pass "long listing: 50 suites print no hint"; else fail "long listing: 50 suites: rc=$ll_rc err=$(cat "$LL/.err")"; fi
echo 'bash "$d/many-target.sh"' > "$LL/scripts/test-many-51.sh"
git -C "$LL" add -A && git -C "$LL" commit -q -m more && echo '# y' >> "$LL/scripts/many-target.sh" && git -C "$LL" commit -q -am change2
ll_run
if [ "$ll_rc" -eq 0 ] && [ "$(wc -l < "$LL/.out" | tr -d ' ')" = 51 ] && grep -Fq "51 suites listed" "$LL/.err" && grep -Fq "$ll_hint" "$LL/.err" && ! grep -q 'suites listed' "$LL/.out"; then pass "long listing: 51 suites print the --plan hint on stderr only"; else fail "long listing: 51 suites: rc=$ll_rc err=$(cat "$LL/.err")"; fi
git -C "$LL" branch 'x;id' HEAD~1
( cd "$LL" && bash "$IS" 'x;id..HEAD' 2>"$LL/.err" > "$LL/.out" )
if grep -Fq -- '--plan x\;id..HEAD' "$LL/.err"; then pass "long listing: the hint quotes the range for the shell"; else fail "long listing: unquoted range: err=$(cat "$LL/.err")"; fi
ll_run --shell
if [ "$ll_rc" -eq 0 ] && ! grep -q 'suites listed' "$LL/.err" "$LL/.out"; then pass "long listing: --shell prints no hint"; else fail "long listing: --shell: rc=$ll_rc err=$(cat "$LL/.err")"; fi
HIMMEL_SUITES_LOCAL=1 ll_run --plan
if [ "$ll_rc" -eq 0 ] && [ "$(grep -c '^LOCAL ' "$LL/.out")" = 51 ] && ! grep -q 'suites listed' "$LL/.err" "$LL/.out"; then pass "long listing: --plan prints no hint"; else fail "long listing: --plan: rc=$ll_rc err=$(cat "$LL/.err")"; fi
rm -rf "$LL"
fi

if _part a; then
BT="$(fixture_mktemp_dir)" || exit 1
bt_git() { git -C "$BT" -c user.email=t@e -c user.name=t "$@"; }
bt_mk() { mkdir -p "$BT/$(dirname "$1")"; printf '%s' "$2" > "$BT/$1"; }
( fixture_enter_git_init_dir "$BT" && git init -q ) || exit 1
bt_mk scripts/lib/target-lib.sh $'# t\n'
bt_mk scripts/tools/bus $'# b\n'
bt_users() {
    local i
    for ((i = $1; i <= $2; i++)); do
        bt_mk "scripts/var/u $i.sh" $'T="$d/lib/target-lib.sh"\nsource "$T"\n'
        bt_mk "scripts/var/test-u$i.sh" "bash \"\$d/u $i.sh\""$'\n'
        bt_mk "scripts/var/s$i.sh" $'B="$d/tools/bus"\n. "$B"'
        bt_mk "scripts/var/test-s$i.sh" "bash \"\$d/s$i.sh\""$'\n'
    done
}
bt_users 1 3
bt_mk scripts/var/prose.sh $'MSG="please run target-lib.sh before anything else"\necho "$MSG"\nsource "$other"\n'
bt_mk scripts/var/test-prose.sh $'bash "$d/prose.sh"\n'
bt_change() {
    printf '# x\n' >> "$BT/scripts/lib/target-lib.sh"
    printf '# x\n' >> "$BT/scripts/tools/bus"
    bt_git add -A && bt_git commit -q -m c && bt_range="$(git -C "$BT" rev-parse HEAD~1)..$(git -C "$BT" rev-parse HEAD)"
}
bt_git add -A
bt_git commit -q -m base
bt_change
BT_REAL_GIT="$(command -v git)"
mkdir -p "$BT/.git/shim"
cat > "$BT/.git/shim/git" <<'SHIM'
#!/bin/sh
printf '%s\n' "$*" >> "$BT_LOG"
if [ "$1 $2" = "cat-file --batch" ]; then
    case "${BT_BREAK:-}" in
        lacks) sed '$d' | "$BT_REAL_GIT" "$@"; exit ;;
        missing) sed '$s/$/.gone/' | "$BT_REAL_GIT" "$@"; exit ;;
        cut) "$BT_REAL_GIT" "$@" | head -c 70; exit 0 ;;
        fails) "$BT_REAL_GIT" "$@"; exit 1 ;;
    esac
fi
exec "$BT_REAL_GIT" "$@"
SHIM
chmod +x "$BT/.git/shim/git"
bt_is() { ( cd "$BT" && BT_LOG="$BT/.git/shim/log" BT_REAL_GIT="$BT_REAL_GIT" BT_BREAK="${1:-}" PATH="$BT/.git/shim:$PATH" bash "$IS" "$bt_range" 2>"$BT/.git/shim/err" ); }
bt_shows() { : > "$BT/.git/shim/log"; bt_is >/dev/null; grep -c '^show ' "$BT/.git/shim/log"; }
bt_want() { local i; for ((i = 1; i <= $1; i++)); do printf 'scripts/var/test-s%s.sh\nscripts/var/test-u%s.sh\n' "$i" "$i"; done | LC_ALL=C sort; }
bt_few="$(bt_shows)"
if [ "$(bt_is | LC_ALL=C sort)" = "$(bt_want 3)" ]; then pass "batch: assigned and sourced scripts keep their suites, a prose assignment does not"; else fail "batch: 3 users: $(bt_is)"; fi
bt_users 4 12
bt_git add -A
bt_git commit -q -m more
bt_change
bt_many="$(bt_shows)"
if [ "$(bt_is | LC_ALL=C sort)" = "$(bt_want 12)" ]; then pass "batch: the same with 12 users of each kind"; else fail "batch: 12 users: $(bt_is)"; fi
if [ "$bt_many" -eq "$bt_few" ]; then pass "batch: git show calls do not grow with the number of assignment files ($bt_few)"; else fail "batch: git show calls grew from $bt_few to $bt_many"; fi
printf 'T="$d/lib/target-lib.sh" # caf\351\nsource "$T"\n' > "$BT/scripts/var/latin.sh"
printf '# \0\nT="$d/lib/target-lib.sh"\nsource "$T"\n' > "$BT/scripts/var/nul.sh"
for bt_odd in latin nul; do bt_mk "scripts/var/test-$bt_odd.sh" "bash \"\$d/$bt_odd.sh\""$'\n'; done
bt_git add -A || { fail "batch: could not stage the odd fixture"; exit 1; }
bt_git commit -q -m odd || { fail "batch: could not commit the odd fixture"; exit 1; }
bt_change || { fail "batch: could not commit the change after the odd fixture"; exit 1; }
bt_utf8=""
for bt_l in C.UTF-8 en_US.UTF-8; do
    if { bt_charmap="$(LC_ALL="$bt_l"; export LC_ALL; locale charmap)"; } 2>/dev/null && [ "$bt_charmap" = UTF-8 ]; then bt_utf8="$bt_l"; break; fi
    printf '  note  batch: locale %s gives no UTF-8 charmap here\n' "$bt_l"
done
if [ -z "$bt_utf8" ]; then
    fail "batch: neither C.UTF-8 nor en_US.UTF-8 gives the UTF-8 charmap on this host"
elif ! bt_odd_out="$(LC_ALL="$bt_utf8"; export LC_ALL; bt_is)"; then
    fail "batch: lister failed for the odd fixture: $(cat "$BT/.git/shim/err")"
else
    pass "batch: non-UTF-8 script row probed a UTF-8 locale ($bt_utf8)"
    for bt_odd in latin nul; do
        if grepq "$bt_odd_out" -Fx "scripts/var/test-$bt_odd.sh"; then pass "batch: a script that is no clean UTF-8 text ($bt_odd, $bt_utf8) keeps its suite"; else fail "batch: $bt_odd: $bt_odd_out"; fi
    done
fi
for bt_break in lacks missing cut fails; do
    bt_rc=0
    bt_is "$bt_break" >/dev/null || bt_rc=$?
    if [ "$bt_rc" -eq 2 ] && grep -q 'failed — cannot trust' "$BT/.git/shim/err"; then pass "batch: a batch that $bt_break ends with an error"; else fail "batch: $bt_break: rc=$bt_rc $(cat "$BT/.git/shim/err")"; fi
done
rm -rf "$BT"
fi

echo
if [ "$failures" -eq 0 ]; then echo "OK: all cases passed"; exit 0; fi
echo "FAIL: $failures case(s) failed"
exit 1
