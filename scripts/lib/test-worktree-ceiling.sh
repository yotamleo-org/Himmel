#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$(cd "$HERE/../.." && pwd)"
HELPER="${WORKTREE_CEILING_LIB:-$HERE/worktree-ceiling.sh}"

PASS=0
FAIL=0
pass() { printf 'ok - %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL - %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: want [$2] got [$3]"; fi; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir test-wtc)" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
mkdir -p "$HOME/.himmel"
export HIMMEL_CONFIG_DIR="$HOME/.himmel"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
    HIMMEL_WORKTREE_CEILING HIMMEL_WORKTREE_ALARM DOCTORCAD_WORKTREE_PRUNE

cfg() { printf '%s\n' "$1" > "$HOME/.himmel/config.json"; }
nocfg() { rm -f "$HOME/.himmel/config.json"; }
cli() { bash "$HELPER" "$@"; }

REPO="$TMP/repo"
git init -q -b main "$REPO"
git -C "$REPO" config user.email t@t.invalid
git -C "$REPO" config user.name t
git -C "$REPO" commit -q --allow-empty -m init
mkdir -p "$REPO/.claude/worktrees" "$HOME/.t3/worktrees/proj" "$TMP/elsewhere"

nocfg
check "default ceiling with no config and no env" 100 "$(cli ceiling)"
check "default alarm with no config and no env" 70 "$(cli alarm)"

check "env ceiling applies when no config" 40 "$(HIMMEL_WORKTREE_CEILING=40 cli ceiling)"
check "env alarm applies when no config" 30 "$(HIMMEL_WORKTREE_ALARM=30 cli alarm)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":1000,"HIMMEL_WORKTREE_ALARM":700}}'
check "config ceiling applies" 1000 "$(cli ceiling)"
check "config alarm applies" 700 "$(cli alarm)"
check "config ceiling beats env" 1000 "$(HIMMEL_WORKTREE_CEILING=5 cli ceiling)"
check "config alarm beats env" 700 "$(HIMMEL_WORKTREE_ALARM=5 cli alarm)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":"250"}}'
check "a string config value counts" 250 "$(cli ceiling)"
check "an unset config alarm falls to the default" 70 "$(cli alarm)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":null}}'
check "a null config ceiling falls to env" 40 "$(HIMMEL_WORKTREE_CEILING=40 cli ceiling)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":"lots"}}'
check "a non-numeric config ceiling falls to env" 40 "$(HIMMEL_WORKTREE_CEILING=40 cli ceiling 2>/dev/null)"
check "a non-numeric config ceiling and env fall to the default" 100 "$(HIMMEL_WORKTREE_CEILING=x cli ceiling 2>/dev/null)"

cfg '{not json'
check "an unparseable config falls to env" 40 "$(HIMMEL_WORKTREE_CEILING=40 cli ceiling 2>/dev/null)"
check "an unparseable config and no env fall to the default" 100 "$(cli ceiling 2>/dev/null)"

nocfg
ln -s "$HOME/no-such-config.json" "$HOME/.himmel/config.json"
check "a dangling config link is named as unreadable" 1 "$(cli ceiling 2>&1 >/dev/null | grep -c 'cannot be read')"
check "a dangling config link falls to env" 40 "$(HIMMEL_WORKTREE_CEILING=40 cli ceiling 2>/dev/null)"
nocfg
check "no live worktrees counts zero" 0 "$(cli count --primary "$REPO")"

addwt() { git -C "$REPO" worktree add -q -b "$1" "$2" || { echo "setup: worktree add $1 failed" >&2; exit 1; }; }

addwt a "$REPO/.claude/worktrees/a"
addwt b "$REPO/.claude/worktrees/b"
check "claude worktrees count" 2 "$(cli count --primary "$REPO")"

addwt t "$HOME/.t3/worktrees/proj/t"
check "a t3 worktree counts with the claude ones" 3 "$(cli count --primary "$REPO")"

addwt e "$TMP/elsewhere/e"
[ -d "$TMP/elsewhere/e" ] || { echo "setup: the outside-root worktree is missing" >&2; exit 1; }
check "a worktree outside both roots does not count" 3 "$(cli count --primary "$REPO")"

ln -s "$REPO" "$TMP/repo-alias"
check "a trailing-slash primary counts the same" 3 "$(cli count --primary "$REPO/")"
check "a symlinked primary counts the same" 3 "$(cli count --primary "$TMP/repo-alias")"
check "a relative primary counts the same" 3 "$(cd "$TMP" && cli count --primary repo)"

mkdir -p "$REPO/sub/dir"
check "a subdirectory of the primary counts the same" 3 "$(cli count --primary "$REPO/sub/dir")"
check "the claude worktrees folder counts the same" 3 "$(cli count --primary "$REPO/.claude")"
check "a linked worktree path counts the same" 3 "$(cli count --primary "$REPO/.claude/worktrees/a")"
cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":3,"workflowGuards":{"worktree_ceiling":true}}}'
check "check refuses from a subdirectory at the same count" 1 "$(cli check --primary "$REPO/sub/dir" >/dev/null 2>&1; echo $?)"
nocfg
check "a path outside any repository has no count" 1 "$(cli count --primary "$TMP/elsewhere" >/dev/null 2>&1; echo $?)"

SEP="$TMP/sep"
git init -q -b main --separate-git-dir "$TMP/sepgit" "$SEP"
git -C "$SEP" config user.email t@t.invalid
git -C "$SEP" config user.name t
git -C "$SEP" commit -q --allow-empty -m init
mkdir -p "$SEP/.claude/worktrees" "$SEP/sub"
git -C "$SEP" worktree add -q -b sa "$SEP/.claude/worktrees/sa" || { echo "setup: separate-git-dir worktree add failed" >&2; exit 1; }
check "a separate-git-dir primary counts its worktrees" 1 "$(cli count --primary "$SEP")"
check "a subdirectory of a separate-git-dir primary counts the same" 1 "$(cli count --primary "$SEP/sub")"
check "a linked worktree of a separate-git-dir repository counts the same" 1 "$(cli count --primary "$SEP/.claude/worktrees/sa")"

META="$TMP/meta"
REAL="$TMP/real"
mkdir -p "$META"
git init -q -b main --separate-git-dir "$META/.git" "$REAL"
git -C "$REAL" config user.email t@t.invalid
git -C "$REAL" config user.name t
printf 'x\n' > "$REAL/tracked.txt"
git -C "$REAL" add tracked.txt
git -C "$REAL" commit -q -m init
mkdir -p "$REAL/.claude/worktrees"
git -C "$REAL" worktree add -q -b ra "$REAL/.claude/worktrees/ra" || { echo "setup: dot-git-named separate-git-dir worktree add failed" >&2; exit 1; }
check "a separate git dir named .git has its checkout counted" 1 "$(cli count --primary "$REAL")"
check "a linked worktree of a separate git dir named .git is counted, not the metadata folder" 1 "$(cli count --primary "$REAL/.claude/worktrees/ra")"
check "the metadata folder of a separate git dir named .git counts the same" 1 "$(cli count --primary "$META")"
cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":1,"workflowGuards":{"worktree_ceiling":true}}}'
check "check refuses at the ceiling from such a linked worktree" 1 "$(cli check --primary "$REAL/.claude/worktrees/ra" >/dev/null 2>&1; echo $?)"
cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":1}}'
check "check allows at ceiling when worktree_ceiling guard is default OFF" 0 "$(cli check --primary "$REAL/.claude/worktrees/ra" >/dev/null 2>&1; echo $?)"
cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":2,"workflowGuards":{"worktree_ceiling":true}}}'
check "check passes under the ceiling from such a linked worktree" 0 "$(cli check --primary "$REAL/.claude/worktrees/ra" >/dev/null 2>&1; echo $?)"
nocfg

DEL="$TMP/del"
git init -q -b main "$DEL"
git -C "$DEL" config user.email t@t.invalid
git -C "$DEL" config user.name t
printf 'x\n' > "$DEL/first.txt"
git -C "$DEL" add first.txt
git -C "$DEL" commit -q -m init
mkdir -p "$DEL/.claude/worktrees"
git -C "$DEL" worktree add -q -b da "$DEL/.claude/worktrees/da" || { echo "setup: worktree add in the deleted-file repository failed" >&2; exit 1; }
rm -f "$DEL/first.txt"
if [ ! -e "$DEL/first.txt" ]; then pass "the first tracked file is deleted in the fixture"; else fail "the first tracked file is still present in the fixture"; fi
check "a primary whose first tracked file is deleted counts its worktrees" 1 "$(cli count --primary "$DEL")"
check "a linked worktree of that primary counts the same" 1 "$(cli count --primary "$DEL/.claude/worktrees/da")"

NEST="$TMP/outer/.claude/worktrees/standalone"
mkdir -p "$NEST"
git init -q -b main "$NEST"
git -C "$NEST" config user.email t@t.invalid
git -C "$NEST" config user.name t
git -C "$NEST" commit -q --allow-empty -m init
check "a standalone repository under a claude worktrees folder does not count itself" 0 "$(cli count --primary "$NEST")"
git -C "$NEST" worktree add -q -b na "$NEST/.claude/worktrees/na" || { echo "setup: worktree add in the nested repository failed" >&2; exit 1; }
check "a linked worktree of that nested repository counts once" 1 "$(cli count --primary "$NEST")"

check "count from inside a linked worktree finds the same primary" 3 "$(cd "$REPO/.claude/worktrees/a" && cli count)"

check "check passes under the ceiling" 0 "$(cli check --primary "$REPO" >/dev/null 2>&1; echo $?)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":3,"workflowGuards":{"worktree_ceiling":true}}}'
out=$(cli check --primary "$REPO" --label unit 2>&1); rc=$?
check "check refuses once live reaches the config ceiling, t3 included" 1 "$rc"
case "$out" in *"ERR unit: worktree ceiling reached (3 live >= 3)"*) pass "refusal names label, live and ceiling" ;; *) fail "refusal text: $out" ;; esac
case "$out" in *"HIMMEL_WORKTREE_CEILING"*) pass "refusal names the key to raise" ;; *) fail "refusal does not name the key: $out" ;; esac

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":0,"workflowGuards":{"worktree_ceiling":true}}}'
check "a zero ceiling refuses every worktree while the guard is on" 1 "$(cli check --primary "$REPO" >/dev/null 2>&1; echo $?)"

cfg '{"policy":{"HIMMEL_WORKTREE_CEILING":4,"workflowGuards":{"worktree_ceiling":true}}}'
check "check passes one under the ceiling" 0 "$(cli check --primary "$REPO" >/dev/null 2>&1; echo $?)"

cfg '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}'
check "env ceiling refuses when no config ceiling" 1 "$(HIMMEL_WORKTREE_CEILING=3 cli check --primary "$REPO" >/dev/null 2>&1; echo $?)"

SHIM="$TMP/shim"
mkdir -p "$SHIM"
REAL_GIT=$(command -v git)
cat > "$SHIM/git" <<EOF
#!/bin/sh
case " \$* " in
    *" worktree list "*) echo "fatal: shim" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$SHIM/git"
out=$(PATH="$SHIM:$PATH" cli check --primary "$REPO" --label unit 2>&1); rc=$?
check "an unreadable worktree list refuses when enabled" 1 "$rc"
case "$out" in *"cannot read worktree list"*) pass "unreadable list says so" ;; *) fail "unreadable list text: $out" ;; esac
nocfg
check "default OFF allows even when worktree count reaches env ceiling" 0 "$(HIMMEL_WORKTREE_CEILING=3 cli check --primary "$REPO" >/dev/null 2>&1; echo $?)"
check "enabled prints disabled by default" "disabled 0" "$(out=$(cli enabled); echo "$out $?")"
cfg '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}'
check "enabled prints enabled when switched on" "enabled 0" "$(out=$(cli enabled); echo "$out $?")"
nocfg
check "an unreadable worktree list has no count" 1 "$(PATH="$SHIM:$PATH" cli count --primary "$REPO" >/dev/null 2>&1; echo $?)"

# shellcheck source=scripts/lib/worktree-ceiling.sh
out=$( ( . "$HELPER"; wtc_ceiling ) )
check "sourcing exposes wtc_ceiling" 100 "$out"
# shellcheck source=scripts/lib/worktree-ceiling.sh
out=$( ( . "$HELPER"; wtc_live_count "$REPO" ) )
check "sourcing exposes wtc_live_count" 3 "$out"

check "an unknown verb is a usage error" 2 "$(cli bogus >/dev/null 2>&1; echo $?)"

nocfg
check "prune is allowed with no config and no env" 0 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
check "env off stops the prune" 1 "$(DOCTORCAD_WORKTREE_PRUNE=off cli prune-allowed >/dev/null 2>&1; echo $?)"
cfg '{"policy":{"DOCTORCAD_WORKTREE_PRUNE":"off"}}'
check "config off stops the prune" 1 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
check "env on cannot lift a config off" 1 "$(DOCTORCAD_WORKTREE_PRUNE=on cli prune-allowed >/dev/null 2>&1; echo $?)"
cfg '{"policy":{"DOCTORCAD_WORKTREE_PRUNE":"on"}}'
check "a config value other than off allows the prune" 0 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
cfg '{not json'
check "an unparseable config stops the prune" 1 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
nocfg
ln -s "$HOME/no-such-config.json" "$HOME/.himmel/config.json"
check "a dangling config link stops the prune" 1 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
nocfg
mkdir "$HOME/.himmel/config.json"
check "a folder at the config path stops the prune" 1 "$(cli prune-allowed >/dev/null 2>&1; echo $?)"
rmdir "$HOME/.himmel/config.json"

CREATORS="scripts/_new-worktree.sh
scripts/telegram/dispatch-lane.sh
scripts/handover/chief-kit/series-next.sh
scripts/handover/chief-kit/shepherd.sh"
for f in $CREATORS; do
    code=$(grep -vE '^[[:space:]]*(#|//)' "$W/$f")
    if grep -qF 'worktree-ceiling.sh' <<<"$code"; then pass "creator $f calls the shared ceiling helper"; else fail "creator $f does not call the shared ceiling helper"; fi
    if grep -qE 'HIMMEL_WORKTREE_(CEILING|ALARM):-[0-9]' <<<"$code"; then fail "creator $f still hardcodes a ceiling default"; else pass "creator $f hardcodes no ceiling default"; fi
done
DL="$W/scripts/telegram/dispatch-lane.sh"
fn=$(awk '/^ceiling_check\(\) \{/,/^\}/' "$DL")
if grep -qF 'worktree-ceiling.sh" check' <<<"$fn" && grep -qE '\|\| exit [1-9]' <<<"$fn"; then pass "dispatch-lane ceiling_check exits non-zero on a refusal"; else fail "dispatch-lane ceiling_check does not exit on a refusal"; fi
adds=$(grep -vE '^[[:space:]]*#' "$DL" | grep -cE 'git -C .{1,6}CWD.{1,2} worktree add' || true)
[ "$adds" -gt 0 ] || fail "dispatch-lane has no worktree add to guard"
guarded=$(grep -B1 -E 'git -C .{1,6}CWD.{1,2} worktree add' "$DL" | grep -cE '^[[:space:]]*ceiling_check$' || true)
check "every dispatch-lane worktree add is directly preceded by ceiling_check" "$adds" "$guarded"
if grep -qE '\$\{?HIMMEL_WORKTREE_(CEILING|ALARM)' <(grep -vE '^[[:space:]]*(#|//)' "$W/scripts/worktree.sh"); then fail "worktree.sh reads the ceiling env itself"; else pass "worktree.sh reads the ceiling only through the helper"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
