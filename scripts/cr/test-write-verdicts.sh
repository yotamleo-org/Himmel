#!/usr/bin/env bash
# Smoke test for scripts/cr/write-verdicts.sh.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/write-verdicts.sh"

fail=0
check() { [ "$1" = "$2" ] || { echo "FAIL: $3 — got '$1' want '$2'"; fail=1; }; }
absent() { grep -q "$1" "$2"; [ "$?" -eq 1 ]; }

tmp="$(mktemp -d -t write-verdicts.XXXXXX)"; trap 'rm -rf "$tmp"' EXIT

repo="$tmp/repo"
mkdir -p "$repo"
(
  cd "$repo" || exit 1
  git init -q -b main .
  git config user.email t@t
  git config user.name t
  git config commit.gpgsign false
  git commit -q --allow-empty -m init
)
git_dir="$repo/.git"

( cd "$repo" && printf 'VERDICT [x-1] = disproved\nVERDICT [codex-adv-2] = agreed\n' | bash "$SCRIPT" prior-blocking --branch t1 )
rc=$?
check "$rc" "0" "T1 rc"
check "$(cat "$git_dir/cr-prior-blocking/t1")" "VERDICT [x-1] = disproved
VERDICT [codex-adv-2] = agreed" "T1 contents"

( cd "$repo" && printf 'VERDICT [coderabbit-3] = unaddressed\n' | bash "$SCRIPT" aggregate --branch t1 )
check "$?" "0" "T2 rc"
[ -f "$git_dir/cr-aggregate-verdicts/t1" ] || { echo "FAIL: T2 aggregate file missing"; fail=1; }
check "$(cat "$git_dir/cr-aggregate-verdicts/t1")" "VERDICT [coderabbit-3] = unaddressed" "T2 aggregate contents"
check "$(cat "$git_dir/cr-prior-blocking/t1")" "VERDICT [x-1] = disproved
VERDICT [codex-adv-2] = agreed" "T2 prior-blocking untouched by aggregate write"

( cd "$repo" && printf 'VERDICT [a-1] = conflict\n' | bash "$SCRIPT" prior-blocking --branch feat/acme-2131/sub )
check "$?" "0" "T3 rc"
check "$(cat "$git_dir/cr-prior-blocking/feat/acme-2131/sub")" "VERDICT [a-1] = conflict" "T3 contents"

mkdir -p "$git_dir/cr-prior-blocking"
printf 'SENTINEL — do not overwrite' >"$git_dir/cr-prior-blocking/t4"
( cd "$repo" && printf 'VERDICT [x-1] = disproved\nnot a verdict line\n' | bash "$SCRIPT" prior-blocking --branch t4 ) 2>"$tmp/err4.txt"
rc=$?
check "$rc" "2" "T4 rc"
check "$(cat "$git_dir/cr-prior-blocking/t4")" "SENTINEL — do not overwrite" "T4 target untouched"
grep -q 'malformed verdict line at line 2' "$tmp/err4.txt" || { echo "FAIL: T4 missing line-numbered diagnostic"; fail=1; }
absent 'not a verdict line' "$tmp/err4.txt" || { echo "FAIL: T4 diagnostic leaked the offending line's content"; fail=1; }

( cd "$repo" && printf 'VERDICT [x-1] = disproved\n' | bash "$SCRIPT" prior-blocking --branch "../../evil" ) 2>"$tmp/err4b.txt"
check "$?" "2" "T4b rc"
[ ! -e "$repo/evil" ] || { echo "FAIL: T4b escaped into $repo/evil"; fail=1; }
[ ! -e "$tmp/evil" ] || { echo "FAIL: T4b escaped into $tmp/evil"; fail=1; }
grep -q "'\\.\\.' path segment" "$tmp/err4b.txt" || { echo "FAIL: T4b missing '..'-segment diagnostic"; fail=1; }

( cd "$repo" && printf 'VERDICT [x-1] = disproved\n' | bash "$SCRIPT" prior-blocking --branch "C:/tmp/x" ) 2>"$tmp/err4c.txt"
check "$?" "2" "T4c rc"
grep -q 'drive-absolute' "$tmp/err4c.txt" || { echo "FAIL: T4c missing drive-absolute diagnostic"; fail=1; }

( cd "$repo" && printf 'VERDICT [x-1] = disproved\n' | bash "$SCRIPT" prior-blocking --branch ) 2>"$tmp/err4d.txt"
check "$?" "2" "T4d rc"

mkdir -p "$git_dir/cr-prior-blocking"
printf 'SENTINEL — do not overwrite via symlink' >"$tmp/symlink-victim.txt"
ln -s "$tmp/symlink-victim.txt" "$git_dir/cr-prior-blocking/t4e" 2>/dev/null
if [ -L "$git_dir/cr-prior-blocking/t4e" ]; then
  ( cd "$repo" && printf 'VERDICT [x-1] = disproved\n' | bash "$SCRIPT" prior-blocking --branch t4e ) 2>"$tmp/err4e.txt"
  check "$?" "2" "T4e rc"
  check "$(cat "$tmp/symlink-victim.txt")" "SENTINEL — do not overwrite via symlink" "T4e symlink target untouched"
  grep -q 'symlink' "$tmp/err4e.txt" || { echo "FAIL: T4e missing symlink diagnostic"; fail=1; }

  mkdir -p "$tmp/walktest-victim-dir"
  ln -s "$tmp/walktest-victim-dir" "$git_dir/cr-prior-blocking/walktest"
  ( cd "$repo" && printf 'VERDICT [x-1] = disproved\n' | bash "$SCRIPT" prior-blocking --branch walktest/x ) 2>"$tmp/err4f.txt"
  check "$?" "2" "T4f rc"
  [ ! -e "$tmp/walktest-victim-dir/x" ] || { echo "FAIL: T4f wrote through the ancestor-component symlink"; fail=1; }
  grep -q 'symlink' "$tmp/err4f.txt" || { echo "FAIL: T4f missing symlink diagnostic"; fail=1; }
else
  rm -f "$git_dir/cr-prior-blocking/t4e"
  echo "SKIP T4e/T4f: platform cannot create symlinks without elevated privilege"
fi

( cd "$repo" && printf '' | bash "$SCRIPT" prior-blocking --branch t5 )
check "$?" "0" "T5 rc"
[ -f "$git_dir/cr-prior-blocking/t5" ] || { echo "FAIL: T5 file missing"; fail=1; }
check "$(wc -c <"$git_dir/cr-prior-blocking/t5" | tr -d ' ')" "0" "T5 empty file"

nonrepo="$tmp/nonrepo"; mkdir -p "$nonrepo"
( cd "$nonrepo" && printf 'VERDICT [x-1] = agreed\n' | bash "$SCRIPT" prior-blocking --branch t6 ) >/dev/null 2>"$tmp/err6.txt"
check "$?" "3" "T6 rc"
grep -q 'not a git repository' "$tmp/err6.txt" || { echo "FAIL: T6 missing not-a-repo diagnostic"; fail=1; }

git -C "$repo" checkout -q -b t7-current
( cd "$repo" && printf 'VERDICT [b-1] = agreed\n' | bash "$SCRIPT" prior-blocking --branch t7-explicit )
check "$?" "0" "T7 rc"
[ -f "$git_dir/cr-prior-blocking/t7-explicit" ] || { echo "FAIL: T7 explicit-branch file missing"; fail=1; }
[ ! -e "$git_dir/cr-prior-blocking/t7-current" ] || { echo "FAIL: T7 wrote to the current branch instead of --branch"; fail=1; }

mkdir -p "$git_dir/cr-prior-blocking"
printf 'SENTINEL — do not overwrite' >"$git_dir/cr-prior-blocking/t8"
( cd "$repo" && printf 'VERDICT [x-1] = deferred\n' | bash "$SCRIPT" prior-blocking --branch t8 ) 2>"$tmp/err8.txt"
check "$?" "2" "T8 rc (bare deferred rejected)"
check "$(cat "$git_dir/cr-prior-blocking/t8")" "SENTINEL — do not overwrite" "T8 target untouched"

( cd "$repo" && printf 'VERDICT [x-1] = deferred -> ACME-2375\n' | bash "$SCRIPT" prior-blocking --branch t9 )
check "$?" "0" "T9 rc (deferred with ticket accepted)"
check "$(cat "$git_dir/cr-prior-blocking/t9")" "VERDICT [x-1] = deferred -> ACME-2375" "T9 contents"

( cd "$repo" && printf 'VERDICT [x-1] = deferred -> not-a-ticket\n' | bash "$SCRIPT" prior-blocking --branch t10 ) 2>"$tmp/err10.txt"
check "$?" "2" "T10 rc (malformed ticket rejected)"

printf 'VERDICT [x-1] = disproved\nVERDICT [codex-adv-2] = agreed\n' >"$tmp/ff11.txt"
( cd "$repo" && bash "$SCRIPT" prior-blocking --branch t11 --from-file "$tmp/ff11.txt" )
check "$?" "0" "T11 rc"
check "$(cat "$git_dir/cr-prior-blocking/t11")" "VERDICT [x-1] = disproved
VERDICT [codex-adv-2] = agreed" "T11 contents"

( cd "$repo" && bash "$SCRIPT" prior-blocking --branch t12 --from-file "$tmp/does-not-exist.txt" ) 2>"$tmp/err12.txt"
check "$?" "2" "T12 rc (missing --from-file path)"
[ ! -e "$git_dir/cr-prior-blocking/t12" ] || { echo "FAIL: T12 wrote a target for a missing --from-file path"; fail=1; }
grep -q 'does not exist' "$tmp/err12.txt" || { echo "FAIL: T12 missing not-exist diagnostic"; fail=1; }

printf 'VERDICT [x-1] = agreed\n' >"$tmp/ff13-real.txt"
ln -s "$tmp/ff13-real.txt" "$tmp/ff13-link.txt" 2>/dev/null
if [ -L "$tmp/ff13-link.txt" ]; then
  ( cd "$repo" && bash "$SCRIPT" prior-blocking --branch t13 --from-file "$tmp/ff13-link.txt" ) 2>"$tmp/err13.txt"
  check "$?" "2" "T13 rc (symlinked --from-file path)"
  [ ! -e "$git_dir/cr-prior-blocking/t13" ] || { echo "FAIL: T13 wrote a target reading through a symlinked --from-file path"; fail=1; }
  grep -q 'symlink' "$tmp/err13.txt" || { echo "FAIL: T13 missing symlink diagnostic"; fail=1; }
else
  echo "SKIP T13: platform cannot create symlinks without elevated privilege"
fi

printf 'VERDICT [x-1] = agreed\n' >"$tmp/ff14.txt"
chmod 000 "$tmp/ff14.txt"
if [ "$(id -u)" != "0" ]; then
  ( cd "$repo" && bash "$SCRIPT" prior-blocking --branch t14 --from-file "$tmp/ff14.txt" ) 2>"$tmp/err14.txt"
  check "$?" "2" "T14 rc (unreadable --from-file path)"
  [ ! -e "$git_dir/cr-prior-blocking/t14" ] || { echo "FAIL: T14 wrote a target for an unreadable --from-file path"; fail=1; }
  grep -q 'not readable' "$tmp/err14.txt" || { echo "FAIL: T14 missing not-readable diagnostic"; fail=1; }
else
  echo "SKIP T14: running as root, mode bits do not block reads"
fi
chmod 644 "$tmp/ff14.txt"

: >"$tmp/ff15.txt"
( cd "$repo" && bash "$SCRIPT" prior-blocking --branch t15 --from-file "$tmp/ff15.txt" ) 2>"$tmp/err15.txt"
check "$?" "0" "T15 rc (empty --from-file path)"
check "$(wc -c <"$git_dir/cr-prior-blocking/t15" | tr -d ' ')" "0" "T15 empty target file"

( cd "$repo" && printf 'SWEEP [codex-1@abc1234] class=unquoted path :: sites=a.sh:1, b.sh:4\n' | bash "$SCRIPT" sweep --branch feat/t16 )
check "$?" "0" "T16 rc (multi-site sweep)"
printf 'SWEEP [glm-2@abcdef0123] class=stale doc line :: single-site search=git grep -n stale docs/\n' >"$tmp/ff16.txt"
( cd "$repo" && bash "$SCRIPT" sweep --branch feat/t16 --from-file "$tmp/ff16.txt" )
check "$?" "0" "T16 rc (single-site sweep)"
check "$(cat "$git_dir/cr-class-sweeps/feat/t16")" "SWEEP [codex-1@abc1234] class=unquoted path :: sites=a.sh:1, b.sh:4
SWEEP [glm-2@abcdef0123] class=stale doc line :: single-site search=git grep -n stale docs/" "T16 appended contents"

for bad in 'SWEEP [codex-1@abc1234] class=x :: sites=a.sh:1' \
           'SWEEP [codex-1@abc1234] class= :: sites=a.sh:1, b.sh:2' \
           'SWEEP [codex-1] class=x :: sites=a.sh:1, b.sh:2' \
           'SWEEP [codex-1@abc1234] class=x :: single-site search=' \
           'VERDICT [codex-1] = agreed'; do
  ( cd "$repo" && printf 'SWEEP [ok-1@abc1234] class=x :: sites=a, b\n%s\n' "$bad" | bash "$SCRIPT" sweep --branch feat/t16 ) 2>/dev/null
  check "$?" "2" "T17 rc for '$bad'"
done
check "$(wc -l <"$git_dir/cr-class-sweeps/feat/t16" | tr -d ' ')" "2" "T17 sweep file untouched"

( cd "$repo" && printf 'SWEEP [codex-1@abc1234] class=x :: sites=a, b\n' | bash "$SCRIPT" aggregate --branch t18 ) 2>/dev/null
check "$?" "2" "T18 rc (SWEEP line in aggregate mode)"

(
  cd "$repo" || exit 1
  git checkout -q -b feat/t19
  printf 'echo a\n' > a.sh; printf 'echo b\n' > b.sh
  git add a.sh b.sh && git commit -q -m "t19 sites"
)
t19_head=$(git -C "$repo" rev-parse --verify refs/heads/feat/t19)
printf '{"kind":"finding","head":"%s","branch":"feat/t19","model":"codex","finding_id":"t19-1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}\n' "$t19_head" >> "$git_dir/cr-critic-scores.jsonl"
( cd "$repo" && printf 'SWEEP [t19-1@%s] class=x :: sites=a.sh:1, nope.sh:2\n' "${t19_head:0:12}" | bash "$SCRIPT" sweep --branch feat/t19 ) 2>"$tmp/err19.txt"
check "$?" "2" "T19 rc (record the gate would refuse)"
[ ! -e "$git_dir/cr-class-sweeps/feat/t19" ] || { echo "FAIL: T19 refused record was written"; fail=1; }
grep -q 'site-not-at-tip:nope.sh' "$tmp/err19.txt" || { echo "FAIL: T19 refusal does not name the fault"; fail=1; }
( cd "$repo" && printf 'SWEEP [t19-1@%s] class=x :: sites=a.sh:1, b.sh:2\n' "${t19_head:0:12}" | bash "$SCRIPT" sweep --branch feat/t19 )
check "$?" "0" "T19 rc (record the gate accepts)"
check "$(wc -l <"$git_dir/cr-class-sweeps/feat/t19" | tr -d ' ')" "1" "T19 accepted record landed"

printf 'echo c\n' > "$repo/c.sh"
( cd "$repo" && printf 'SWEEP [t19-1@%s] class=y :: sites=a.sh:1, c.sh:1\n' "${t19_head:0:12}" | bash "$SCRIPT" sweep --branch feat/t19 ) 2>"$tmp/err20.txt"
check "$?" "2" "T20 rc (site not yet committed)"
grep -q 'site-not-at-tip:c.sh' "$tmp/err20.txt" || { echo "FAIL: T20 refusal does not name the uncommitted site"; fail=1; }
( cd "$repo" && git add c.sh && git commit -q -m "t20 site" )
( cd "$repo" && printf 'SWEEP [t19-1@%s] class=y :: sites=a.sh:1, c.sh:1\n' "${t19_head:0:12}" | bash "$SCRIPT" sweep --branch feat/t19 )
check "$?" "0" "T20 rc (site committed)"

stale_re='Operator note|primary-checkout>/scripts/cr/write-verdicts'
printf '   #   Operator note: the operator also needs <primary-checkout>/scripts/cr/write-verdicts.sh\n' | grep -Eq "$stale_re" \
  || { echo "FAIL: T21 positive control — stale-note matcher did not fire"; fail=1; }
for ref in pr-check-ref/31-step3-adjudicate.md pr-check-ref/40-step4-crosscheck.md write-verdicts.sh; do
  f="$DIR/$ref"
  [ -s "$f" ] || { echo "FAIL: T21 $ref is missing or empty, nothing scanned"; fail=1; continue; }
  grep -Eq "$stale_re" "$f"; grc=$?
  [ "$grc" -eq 1 ] || { echo "FAIL: T21 $ref stale-note scan rc=$grc (0 = stale note present, 2 = grep error)"; fail=1; }
done

t22_head=$(git -C "$repo" rev-parse --verify refs/heads/feat/t19)
printf '{"kind":"finding","head":"%s","branch":"feat/t22","model":"codex","finding_id":"t22-1","severity":"imp","file":"a.sh","line":1}\n{"kind":"finding","head":"%s","branch":"feat/t22","model":"codex","finding_id":"t22-2","severity":"sug","file":"b.sh","line":1}\n' "$t22_head" "$t22_head" >> "$git_dir/cr-critic-scores.jsonl"
( cd "$repo" && printf 'VERDICT [t22-1] = agreed\nVERDICT [t22-2] = disproved\nVERDICT [t22-ghost] = agreed\n' | bash "$SCRIPT" aggregate --branch feat/t22 ) 2>"$tmp/err22.txt"
check "$?" "0" "T22 rc (hint never refuses)"
check "$(wc -l <"$git_dir/cr-aggregate-verdicts/feat/t22" | tr -d ' ')" "3" "T22 aggregate file written whole"
grep -q "SWEEP \[t22-1@$t22_head\]" "$tmp/err22.txt" || { echo "FAIL: T22 the agreed finding's owed sweep is not named with its head"; fail=1; }
grep -q 'a\.sh' "$tmp/err22.txt" || { echo "FAIL: T22 the hint does not offer the finding's own file as the first site"; fail=1; }
grep -q 'write-verdicts.sh sweep --branch' "$tmp/err22.txt" || { echo "FAIL: T22 the hint does not name the command that records it"; fail=1; }
absent 't22-2' "$tmp/err22.txt" || { echo "FAIL: T22 a disproved finding was named as owing a sweep"; fail=1; }
absent 't22-ghost' "$tmp/err22.txt" || { echo "FAIL: T22 an id with no ledger row was named as owing a sweep"; fail=1; }
( cd "$repo" && printf 'SWEEP [t22-1@%s] class=x :: sites=a.sh:1, b.sh:1\n' "${t22_head:0:12}" | bash "$SCRIPT" sweep --branch feat/t22 )
( cd "$repo" && printf 'VERDICT [t22-1] = agreed\n' | bash "$SCRIPT" aggregate --branch feat/t22 ) 2>"$tmp/err22b.txt"
check "$?" "0" "T22b rc"
absent 'SWEEP \[' "$tmp/err22b.txt" || { echo "FAIL: T22b a covered finding was named again"; fail=1; }
( cd "$repo" && printf 'VERDICT [t22-2] = agreed\n' | bash "$SCRIPT" prior-blocking --branch feat/t22 ) 2>"$tmp/err22c.txt"
absent 'SWEEP \[' "$tmp/err22c.txt" || { echo "FAIL: T22c prior-blocking named a sweep (only the step-4 aggregate write does)"; fail=1; }

vb_files() { for d in cr-prior-blocking cr-aggregate-verdicts cr-class-sweeps; do if [ -f "$git_dir/$d/$1" ]; then sha256sum < "$git_dir/$d/$1" || echo "failed $d"; else echo "missing $d"; fi; done; }
( cd "$repo" \
  && printf 'VERDICT [codex-1] = agreed\nVERDICT [codex-2] = disproved\n' | bash "$SCRIPT" prior-blocking --branch feat/t23a \
  && printf 'SWEEP [codex-1@abc1234] class=x :: sites=a.sh:1, b.sh:4\nSWEEP [codex-2@abc1234] class=y :: single-site search=git grep -n y\n' | bash "$SCRIPT" sweep --branch feat/t23a \
  && printf 'VERDICT [codex-1] = agreed\nVERDICT [codex-2] = disproved\n' | bash "$SCRIPT" aggregate --branch feat/t23a )
cat > "$tmp/batch23.txt" <<'B23'
@prior-blocking
VERDICT [codex-1] = agreed
VERDICT [codex-2] = disproved
@sweep
SWEEP [codex-1@abc1234] class=x :: sites=a.sh:1, b.sh:4

SWEEP [codex-2@abc1234] class=y :: single-site search=git grep -n y
@aggregate
VERDICT [codex-1] = agreed
VERDICT [codex-2] = disproved
B23
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23b --from-file "$tmp/batch23.txt" ) 2>"$tmp/err23.txt"
check "$?" "0" "T23 batch rc"
check "$(vb_files feat/t23b)" "$(vb_files feat/t23a)" "T23 batch files are byte-identical to the separate calls"
absent 'missing\|failed' <(vb_files feat/t23a) || { echo "FAIL: T23 the separate-call baseline is missing a file"; fail=1; }
absent 'missing\|failed' <(vb_files feat/t23b) || { echo "FAIL: T23 the batch is missing a file"; fail=1; }
check "$(wc -l <"$git_dir/cr-class-sweeps/feat/t23b" | tr -d ' ')" "2" "T23 both sweep lines landed"

printf '@prior-blocking\n@aggregate\n' >"$tmp/batch23b.txt"
mkdir -p "$git_dir/cr-prior-blocking/feat" && printf 'VERDICT [z-1] = agreed\n' >"$git_dir/cr-prior-blocking/feat/t23c"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23c --from-file "$tmp/batch23b.txt" )
check "$?" "0" "T23b rc"
[ -f "$git_dir/cr-aggregate-verdicts/feat/t23c" ] && [ ! -s "$git_dir/cr-aggregate-verdicts/feat/t23c" ] && [ -f "$git_dir/cr-prior-blocking/feat/t23c" ] && [ ! -s "$git_dir/cr-prior-blocking/feat/t23c" ] || { echo "FAIL: T23b an empty section did not write an empty file"; fail=1; }
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23g --check --from-file "$tmp/batch23.txt" )
check "$?" "0" "T23b batch --check rc"
[ ! -e "$git_dir/cr-prior-blocking/feat/t23g" ] && [ ! -e "$git_dir/cr-aggregate-verdicts/feat/t23g" ] && [ ! -e "$git_dir/cr-class-sweeps/feat/t23g" ] || { echo "FAIL: T23b batch --check wrote a file"; fail=1; }

mkdir -p "$git_dir/cr-prior-blocking/feat" && printf 'SENTINEL' >"$git_dir/cr-prior-blocking/feat/t23d"
printf '@prior-blocking\nVERDICT [x-1] = agreed\n@aggregate\nVERDICT SECRET-TOKEN\n' >"$tmp/batch23c.txt"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23d --from-file "$tmp/batch23c.txt" ) 2>"$tmp/err23c.txt"
check "$?" "2" "T23c rc"
check "$(cat "$git_dir/cr-prior-blocking/feat/t23d")" "SENTINEL" "T23c an earlier valid section was not written"
[ ! -e "$git_dir/cr-aggregate-verdicts/feat/t23d" ] || { echo "FAIL: T23c the aggregate file was written"; fail=1; }
grep -q 'line 4' "$tmp/err23c.txt" || { echo "FAIL: T23c the diagnostic does not name the line"; fail=1; }
absent 'SECRET-TOKEN' "$tmp/err23c.txt" || { echo "FAIL: T23c the diagnostic leaked the line's content"; fail=1; }

printf 'VERDICT [x-1] = agreed\n' >"$tmp/batch23d.txt"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23e --from-file "$tmp/batch23d.txt" ) 2>/dev/null
check "$?" "2" "T23d a line before any section header is refused"
printf '@elsewhere\nVERDICT [x-1] = agreed\n' >"$tmp/batch23e.txt"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23e --from-file "$tmp/batch23e.txt" ) 2>/dev/null
check "$?" "2" "T23d an unknown section is refused"
printf '@batch\nVERDICT [x-1] = agreed\n' >"$tmp/batch23f.txt"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23e --from-file "$tmp/batch23f.txt" ) 2>/dev/null
check "$?" "2" "T23d a nested batch section is refused"
( cd "$repo" && bash "$SCRIPT" batch --branch feat/t23e ) 2>/dev/null </dev/null
check "$?" "2" "T23d a batch with no input and no sections is refused"
[ ! -e "$git_dir/cr-prior-blocking/feat/t23e" ] || { echo "FAIL: T23d a refused batch wrote a file"; fail=1; }
printf '@prior-blocking\nVERDICT [x-1] = agreed\n' >"$tmp/batch23g.txt" || { echo "FAIL: T23e fixture write"; fail=1; }
snap_before="$(cd "$git_dir" && find cr-prior-blocking cr-aggregate-verdicts cr-class-sweeps -type f -exec sha256sum {} + | sort)" || { echo "FAIL: T23e snapshot"; fail=1; }
[ -n "$snap_before" ] || { echo "FAIL: T23e the baseline snapshot is empty"; fail=1; }
git -C "$repo" checkout -q --detach || { echo "FAIL: T23e could not detach HEAD"; fail=1; }
( cd "$repo" && bash "$SCRIPT" batch --from-file "$tmp/batch23g.txt" ) 2>/dev/null
check "$?" "2" "T23e a batch on a detached HEAD without --branch is refused"
git -C "$repo" checkout -q main || { echo "FAIL: T23e could not return to main"; fail=1; }
snap_after="$(cd "$git_dir" && find cr-prior-blocking cr-aggregate-verdicts cr-class-sweeps -type f -exec sha256sum {} + | sort)" || { echo "FAIL: T23e snapshot"; fail=1; }
check "$snap_after" "$snap_before" "T23e a detached batch wrote no file"

( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=scripts/cr/x.sh:42 guards it\nVERDICT [x-2] = pushback :: evidence=ran %sbash t.sh%s, rc 0\n' '`' '`' | bash "$SCRIPT" aggregate --branch pb1 )
check "$?" "0" "pushback with file:line and with a backticked command is accepted"
check "$(wc -l < "$git_dir/cr-aggregate-verdicts/pb1" | tr -d ' ')" "2" "pushback lines recorded"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=Makefile:42 sets it\n' | bash "$SCRIPT" aggregate --branch pb3 )
check "$?" "0" "an extensionless Makefile:42 citation is accepted"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=the value is %snull%s\n' '`' '`' | bash "$SCRIPT" aggregate --branch pb4 ) 2>/dev/null
check "$?" "2" "a lone inline identifier is not evidence"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=the value is %snull%s, so %sundefined%s is expected\n' '`' '`' '`' '`' | bash "$SCRIPT" aggregate --branch pb5 ) 2>/dev/null
check "$?" "2" "two identifier spans in prose are not a command"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=ci/BuildDockerfile:42 says so\n' | bash "$SCRIPT" aggregate --branch pb6 ) 2>/dev/null
check "$?" "2" "a Dockerfile suffix on another name is not a Dockerfile citation"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=ran %s./scripts/cr/test-x.sh%s and it passed\n' '`' '`' | bash "$SCRIPT" aggregate --branch pb7 )
check "$?" "0" "an argument-free executed script is a command"

printf 'SENTINEL' >"$git_dir/cr-aggregate-verdicts/pb2"
( cd "$repo" && printf 'VERDICT [x-1] = pushback :: evidence=this is wrong\n' | bash "$SCRIPT" aggregate --branch pb2 ) 2>/dev/null
check "$?" "2" "pushback with no concrete evidence is refused"
( cd "$repo" && printf 'VERDICT [x-1] = pushback\n' | bash "$SCRIPT" aggregate --branch pb2 ) 2>/dev/null
check "$?" "2" "a bare pushback is refused"
check "$(cat "$git_dir/cr-aggregate-verdicts/pb2")" "SENTINEL" "a refused pushback leaves the target untouched"

[ "$fail" -eq 0 ] && echo "PASS test-write-verdicts" || exit 1
