#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JDS="$HERE/judge-dir.sh"
BASE="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$BASE" || { echo "FATAL: cannot create $BASE"; exit 1; }
T="$(mktemp -d "$BASE/test-judge-dir.XXXXXX")" || { echo "FATAL: mktemp -d failed"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sessions"
UID_NOW="$(id -u)"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fails=$((fails+1)); fi
}
jd() { env -u TMP_REAP_TMP_ROOT TMP_REAP_SESSIONS_DIR="$T/sessions" "$@"; }

. "$HERE/lib/himmel-tmp.sh"
LEGACY_DIR="$(himmel_judge_scratch_legacy_root)/j9801"
legacy_before="$([ -e "$LEGACY_DIR" ] && echo present || echo absent)"
d="$(jd HIMMEL_TMP_ROOT="$T/root" bash "$JDS" 9801 2>/dev/null)"; rc=$?
check "1. rc 0" "$rc" "0"
check "1. dir is under the disk temp root" "$d" "$T/root/claude-$UID_NOW/j9801"
check "1. holder written" "$([ -s "$d/.holder" ] && echo yes || echo no)" "yes"
check "1. this run made nothing under the legacy scratch root" "$([ -e "$LEGACY_DIR" ] && echo present || echo absent)" "$legacy_before"

err="$(jd HIMMEL_TMP_ROOT=relative/jd-test bash "$JDS" 9802 2>&1 >"$T/refused.out")"; rc=$?
check "2. a root the temp-root helper refuses is refused (rc non-zero)" "$([ "$rc" -ne 0 ] && echo yes || echo no)" "yes"
check "2. refusal prints nothing on stdout" "$(cat "$T/refused.out")" ""
check "2. refusal names the disk temp root" "$(printf '%s\n' "$err" | grep -q 'no disk temp root' && echo yes || echo no)" "yes"

err="$(jd HIMMEL_TMP_ROOT="$T/root" HIMMEL_TMP_FSTYPE_UNKNOWN=1 bash "$JDS" 9814 2>&1 >"$T/unknown.out")"; rc=$?
check "2b. an unreadable filesystem type is a loud refusal (rc non-zero, nothing on stdout)" "$([ "$rc" -ne 0 ] && [ ! -s "$T/unknown.out" ] && echo yes || echo no)" "yes"
check "2b. the refusal names the cause and the operator action" "$(printf '%s\n' "$err" | grep -q 'set HIMMEL_TMP_ROOT to a directory on disk' && echo yes || echo no)" "yes"

d="$(jd HIMMEL_TMP_ROOT="$T/root" bash "$JDS" 9801 b 2>/dev/null)"
check "3. suffix keeps the naming" "$d" "$T/root/claude-$UID_NOW/j9801b"

d="$(TMP_REAP_TMP_ROOT="$T/ovr" TMP_REAP_SESSIONS_DIR="$T/sessions" bash "$JDS" 9803 2>/dev/null)"
check "4. TMP_REAP_TMP_ROOT override" "$d" "$T/ovr/claude-$UID_NOW/j9803"

GUARD="$HERE/hooks/guard-judge-write-scope.sh"
d="$(umask 022; jd HIMMEL_TMP_ROOT="$T/fresh" bash "$JDS" 9810 2>/dev/null)"
check "5. a missing scratch root is made 0700 under umask 022" "$(stat -c %a "$T/fresh/claude-$UID_NOW" 2>/dev/null || stat -f %Lp "$T/fresh/claude-$UID_NOW")" "700"
payload="$(jq -cn --arg p "$d/evidence.md" '{agent_type:"judge-ro",agent_id:"a1",tool_name:"Write",tool_input:{file_path:$p,content:"x"}}')"
check "5. the guard payload was built" "$([ -n "$payload" ] && echo yes || echo no)" "yes"
printf '%s' "$payload" | env HIMMEL_TMP_ROOT="$T/fresh" bash "$GUARD" >/dev/null 2>&1; rc=$?
check "5. the write-scope guard accepts a judge dir on a root judge-dir.sh just made" "$rc" "0"
printf '%s' "$payload" | env HIMMEL_TMP_ROOT="$T/elsewhere-root" bash "$GUARD" >/dev/null 2>&1; rc=$?
check "5. the same payload under another root is refused (the guard reads the path)" "$rc" "2"

mkdir -p "$T/setgid"; chmod g+s "$T/setgid"
d="$(umask 022; jd HIMMEL_TMP_ROOT="$T/setgid" bash "$JDS" 9813 2>/dev/null)"
check "5b. a root made under a setgid parent is still 0700" "$(stat -c %a "$T/setgid/claude-$UID_NOW" 2>/dev/null || stat -f %Lp "$T/setgid/claude-$UID_NOW")" "700"

mkdir -p "$T/loose/claude-$UID_NOW"; chmod 755 "$T/loose/claude-$UID_NOW"
out="$(jd HIMMEL_TMP_ROOT="$T/loose" bash "$JDS" 9811 2>"$T/loose.err")"; rc=$?
check "6. an existing scratch root that is not 0700 is refused" "$([ "$rc" -ne 0 ] && [ -z "$out" ] && echo yes || echo no)" "yes"
check "6. the refusal names the root rule" "$(grep -q 'not a 0700 directory' "$T/loose.err" && echo yes || echo no)" "yes"

mkdir -p "$T/linked" "$T/elsewhere"
ln -s "$T/elsewhere" "$T/linked/claude-$UID_NOW" || { echo "FATAL: cannot link the fixture root"; exit 1; }
out="$(jd HIMMEL_TMP_ROOT="$T/linked" bash "$JDS" 9812 2>"$T/linked.err")"; rc=$?
check "7. a symlinked scratch root is refused" "$([ "$rc" -ne 0 ] && [ -z "$out" ] && echo yes || echo no)" "yes"
check "7. the refusal names the root rule" "$(grep -q 'not a 0700 directory' "$T/linked.err" && echo yes || echo no)" "yes"

bd=$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --branch feat/test z) || exit 1
check "branch scratch name and suffix" "$(basename "$bd" | grep -Ec '^b-feat-test-[0-9a-f]{16}z$')" 1
check "branch holder" "$([ -s "$bd/.holder" ] && echo yes || echo no)" yes
check "branch scratch mode" "$(stat -c %a "$bd" 2>/dev/null || stat -f %Lp "$bd")" 700
jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --branch ../bad >/dev/null 2>&1
check "bad branch refused" "$?" 2

d1="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "mcp:launch:a:b" 2>/dev/null)"; rc1=$?
d2="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "mcp:launch:a-b" 2>/dev/null)"; rc2=$?
check "8. --t3 creates a scratch dir under claude-uid" "$rc1" "0"
t3_pref_ok=no
case "$d1" in "$T/t3root/claude-$UID_NOW"/t3-*) t3_pref_ok=yes ;; esac
check "8. --t3 dir lives under the scratch root with t3- prefix" "$t3_pref_ok" "yes"
check "8. --t3 writes a non-empty .holder file" "$([ -s "$d1/.holder" ] && echo yes || echo no)" "yes"
check "8. --t3 is collision-resistant between a:b and a-b" "$([ "$rc2" = 0 ] && [ "$d1" != "$d2" ] && echo yes || echo no)" "yes"
jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "bad..id" >/dev/null 2>&1; rc_bad=$?
check "8. --t3 refuses '..' in thread id" "$rc_bad" "2"
jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 ":bad-id" >/dev/null 2>&1; rc_bad=$?
check "8. --t3 requires an alphanumeric first thread-id character" "$rc_bad" "2"
check "8. --t3 dir itself is mode 0700" "$(stat -c %a "$d1" 2>/dev/null || stat -f %Lp "$d1")" "700"
d3="$(umask 022; jd HIMMEL_TMP_ROOT="$T/t3perm" bash "$JDS" --t3 "mcp:launch:permcheck" 2>/dev/null)" || { echo "FAIL setup permcheck"; exit 1; }
if [ ! -d "$d3" ] || ! chmod 755 "$d3"; then echo "FAIL chmod permcheck"; exit 1; fi
out="$(jd HIMMEL_TMP_ROOT="$T/t3perm" bash "$JDS" --t3 "mcp:launch:permcheck" 2>"$T/t3perm.err")"; rc_perm=$?
check "8. --t3 refuses an existing non-0700 t3 dir" "$([ "$rc_perm" -ne 0 ] && [ -z "$out" ] && echo yes || echo no)" "yes"
if ! mkdir -p "$T/t3sym/claude-$UID_NOW" "$T/t3symtarget" || ! chmod 700 "$T/t3sym/claude-$UID_NOW"; then echo "FAIL setup t3sym"; exit 1; fi
d4="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "mcp:launch:symprobe" 2>/dev/null)" || { echo "FAIL setup symprobe"; exit 1; }
d4_name="$(basename "$d4")"
[ -n "$d4_name" ] && [ "$d4_name" != "." ] && [ "$d4_name" != "/" ] || { echo "FAIL bad symprobe name"; exit 1; }
ln -s "$T/t3symtarget" "$T/t3sym/claude-$UID_NOW/$d4_name" || { echo "FAIL ln symprobe"; exit 1; }
out="$(jd HIMMEL_TMP_ROOT="$T/t3sym" bash "$JDS" --t3 "mcp:launch:symprobe" 2>"$T/t3sym.err")"; rc_sym=$?
check "8. --t3 refuses a symlinked t3 dir" "$([ "$rc_sym" -ne 0 ] && [ -z "$out" ] && echo yes || echo no)" "yes"

LONG_PAD="$(printf 'a%.0s' $(seq 1 110))"
LONG_TID="thread:delegated-task:command%3Amcp%3Ajudge%3A$LONG_PAD"
d5="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "$LONG_TID" 2>"$T/t3long.err")"; rc5=$?
check "9. --t3 accepts a >128-char delegated-task id with %3A" "$rc5" "0"
d5_base="${d5##*/}"
check "9. --t3 long id dir name stays short (<= 64 bytes)" "$([ -n "$d5_base" ] && [ "${#d5_base}" -le 64 ] && echo yes || echo no)" "yes"
check "9. --t3 long id dir exists with a holder" "$([ -s "$d5/.holder" ] && echo yes || echo no)" "yes"
MAX_TID="$(printf 'a%.0s' $(seq 1 256))"
d6="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "$MAX_TID" 2>/dev/null)"; rc6=$?
check "9. --t3 accepts a 256-char id" "$rc6" "0"
d7="$(jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "${MAX_TID%a}b" 2>/dev/null)"
check "9. --t3 ids differing only in the last char get distinct dirs" "$([ -n "$d6" ] && [ -n "$d7" ] && [ "$d6" != "$d7" ] && echo yes || echo no)" "yes"
# shellcheck disable=SC2016
for bad_tid in "${MAX_TID}a" 'a%ZZb' 'a%2eb' 'a%2Eb' 'a%2fb' 'a%2Fb' 'a%5cb' 'a%5Cb' 'a%00b' 'a%' 'a%2' 'a%%41' 'a/b' 'a\b' 'a b' 'a;b' 'a$b' 'a%2e%2e' 'a..b' '%41b'; do
    jd HIMMEL_TMP_ROOT="$T/t3root" bash "$JDS" --t3 "$bad_tid" >/dev/null 2>&1; rc_b=$?
    check "9. --t3 refuses bad thread id [${bad_tid:0:24}]" "$rc_b" "2"
done

d8="$(cd "$HERE" && jd HIMMEL_TMP_ROOT="$T/t3root" bash judge-dir.sh --t3 "mcp:launch:barename" 2>/dev/null)"; rc8=$?
check "10. --t3 works when run by bare name from scripts/" "$([ "$rc8" = 0 ] && [ -d "$d8" ] && echo yes || echo no)" "yes"

R="$T/repo"
mkdir -p "$R/scripts/lib"
if ! { cp "$JDS" "$R/scripts/judge-dir.sh" && cp "$HERE/lib/himmel-tmp.sh" "$R/scripts/lib/"; }; then echo "FATAL: cannot copy the fixture"; exit 1; fi
g() { git -C "$R" -c user.email=t -c user.name=t -c commit.gpgsign=false "$@"; }
if ! { g init -q -b main && printf 'hidden\n' > "$R/hidden.txt" && printf 'hidden.txt export-ignore\n' > "$R/.gitattributes" \
    && g add -A && g commit -qm base; }; then echo "FATAL: cannot build the fixture repo"; exit 1; fi
base="$(g rev-parse HEAD)"
g checkout -qb pr && printf 'at head\n' > "$R/new.txt" && g add new.txt && g commit -qm head || exit 1
head="$(g rev-parse HEAD)"
g checkout -q main || exit 1
d="$(cd "$R" && jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9820 --head "$head")"; rc=$?
check "11. --head rc 0 and prints only the dir" "$rc:$d" "0:$T/head/claude-$UID_NOW/j9820"
check "11. the tree is at the head, not at the checked out main" "$(cat "$d/tree/new.txt" 2>/dev/null)" "at head"
check "11. an export-ignore file is still in the tree" "$(cat "$d/tree/hidden.txt" 2>/dev/null)" "hidden"
out="$(g status --porcelain)"; rc=$?
check "11. the primary checkout is untouched" "$rc:$out" "0:"
check "11. no scratch index is left in the judge dir" "$([ -e "$d/.index" ] && echo yes || echo no)" "no"
d="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9820 b --head "$base")"
check "11. a suffix and --head combine" "$(basename "$d"):$([ -f "$d/tree/hidden.txt" ] && [ ! -e "$d/tree/new.txt" ] && echo base)" "j9820b:base"
jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9821 --head main >/dev/null 2>&1
check "11. a ref name is refused as --head" "$?" 2
out="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9822 --head "$(printf '0%.0s' $(seq 1 40))" 2>"$T/nohead.err")"; rc=$?
check "11. an unfetched head exits 3 and still prints the dir" "$rc:$out" "3:$T/head/claude-$UID_NOW/j9822"
check "11. the dir is there for a NO-GO, with no tree" "$([ -d "$out" ] && [ ! -e "$out/tree" ] && echo yes)" "yes"
check "11. and says to fetch" "$(grep -c 'run git fetch origin' "$T/nohead.err")" 1

printf '1 stale\n' > "$T/head/claude-$UID_NOW/j9820/.holder" || exit 1
held="$(cat "$T/head/claude-$UID_NOW/j9820/.holder")"
d="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9820 --head "$head" 2>"$T/skip.err")"; rc=$?
check "11b. the skipped dir keeps its own holder" "$(cat "$T/head/claude-$UID_NOW/j9820/.holder")" "$held"
check "11b. a skipped dir prints no error" "$(cat "$T/skip.err")" ""
check "11b. a rejudge over a left-over tree/ gets the next free dir" "$rc:${d##*/}:$(cat "$d/tree/new.txt" 2>/dev/null)" "0:j9820a:at head"
: > "$T/head/claude-$UID_NOW/j9820a/.verdict-written"
d="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9820 --head "$head" 2>/dev/null)"; rc=$?
check "11b. taken and released dirs are both skipped" "$rc:${d##*/}" "0:j9820c"
jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9820 b --head "$head" >/dev/null 2>&1
check "11b. an explicit taken suffix is still refused" "$?" 4

printf '{}' > "$T/sessions/$$.json"
d1="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9823 --head "$head" 2>/dev/null)"
d2="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9823 --head "$head" 2>/dev/null)"
check "11c. two judges under one session get their own dirs" "${d1##*/}:${d2##*/}" "j9823:j9823a"
nohead="$(printf '0%.0s' $(seq 1 40))"
d1="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9826 --head "$nohead" 2>/dev/null)"
d2="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9826 --head "$nohead" 2>/dev/null)"
check "11c. two judges with an unfetched head get their own dirs too" "${d1##*/}:${d2##*/}" "j9826:j9826a"
rm -f "$T/sessions/$$.json"

mkdir "$T/head/claude-$UID_NOW/j9829" && chmod 700 "$T/head/claude-$UID_NOW/j9829" && printf 'keep\n' > "$T/outside" \
    && ln -s "$T/outside" "$T/head/claude-$UID_NOW/j9829/no-tree.txt" || exit 1
out="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9829 --head "$nohead" 2>/dev/null)"; rc=$?
check "11g. a note is never written through a link" "$rc:$(cat "$T/outside"):$([ -L "$out/no-tree.txt" ] && echo link)" "3:keep:"
rm -f "$out/.holder"
d="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9829 --head "$head" 2>/dev/null)"; rc=$?
check "11g. a later good unpack clears the old note" "$rc:${d##*/}:$([ -e "$d/no-tree.txt" ] && echo note)" "0:j9829:"

mkdir "$T/shim" || exit 1
printf '#!/bin/sh\ncase " $* " in *" checkout-index "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$T/shim/git"
chmod +x "$T/shim/git"
out="$(jd PATH="$T/shim:$PATH" HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9827 --head "$head" 2>/dev/null)"; rc=$?
check "11f. a failed unpack exits 3 with no tree" "$rc:${out##*/}:$([ -e "$out/tree" ] && echo tree)" "3:j9827:"
printf '#!/bin/sh\ncase "$*" in "-rf "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v rm)" > "$T/shim/rm"; chmod +x "$T/shim/rm"
out="$(jd PATH="$T/shim:$PATH" HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9828 --head "$head" 2>/dev/null)"; rc=$?
check "11f. a partial tree that cannot be cleared is not called absent" "$rc:$out" "1:"

d="$(jd GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.autocrlf GIT_CONFIG_VALUE_0=true HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9824 --head "$head")"; rc=$?
check "11d. core.autocrlf does not rewrite the tree" "$rc:$(wc -c < "$d/tree/new.txt" | tr -d ' ')" "0:8"
empty="$(g commit-tree "$(g hash-object -t tree /dev/null)" -m empty)" || exit 1
d="$(jd HIMMEL_TMP_ROOT="$T/head" bash "$R/scripts/judge-dir.sh" 9825 --head "$empty")"; rc=$?
check "11e. an empty commit still has a tree/" "$rc:$([ -d "$d/tree" ] && echo yes)" "0:yes"

guard_rc() {
    jq -cn --arg c "$1" --arg w "$R" '{tool_name:"Bash",tool_input:{command:$c},cwd:$w}' \
        | (cd "$R" && bash "$HERE/hooks/block-write-into-main-checkout.sh" >/dev/null 2>&1)
    echo $?
}
check "12. the brief's judge-dir.sh --head call passes the primary-checkout guard" "$(guard_rc "bash $R/scripts/judge-dir.sh 9820 --head $head")" 0
check "12. a git archive pipe into the judge dir is refused" "$(guard_rc "git archive $head | tar -x -C $T/head")" 2
check "12. a git archive pipe into the primary checkout stays refused" "$(guard_rc "git archive $head | tar -x -C $R")" 2

mkdir -p "$T/noproc-bin"
REAL_CAT="$(command -v cat)"
export REAL_CAT
cat > "$T/noproc-bin/cat" <<'EOF'
#!/bin/sh
case "$1" in /proc/*) exit 1 ;; esac
exec "$REAL_CAT" "$@"
EOF
chmod +x "$T/noproc-bin/cat"
cat > "$T/two-judges.sh" <<'EOF'
: > "$TMP_REAP_SESSIONS_DIR/$$.json"
bash "$1" 9830 >/dev/null 2>&1 || exit 9
bash -c ': > "$TMP_REAP_SESSIONS_DIR/$$.json"; bash "$1" 9830 >/dev/null 2>&1; echo $?; :' _ "$1"
:
EOF
got="$(PATH="$T/noproc-bin:$PATH" jd HIMMEL_TMP_ROOT="$T/noproc" bash "$T/two-judges.sh" "$JDS")"
check "13. without /proc a second live session is refused the same dir" "$got" "4"

if [ "$fails" = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
