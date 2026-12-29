#!/usr/bin/env bash
# Tests for scripts/memory/audit-memory-capture.sh.
set -uo pipefail

AUDIT="$(cd "$(dirname "$0")" && pwd)/audit-memory-capture.sh"
[ -x "$AUDIT" ] || chmod +x "$AUDIT"

FAILED=0; SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
export HOME="$SB"
MEM="$SB/memory"; mkdir -p "$MEM"; VAULT="$SB/vault"; mkdir -p "$VAULT"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

assert_rc() { if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 (want $2, got $3)"; FAILED=1; fi; }
run() { MEMORY_CAPTURE_LOG="$SB/capture.jsonl" MEMDIR="$MEM" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 MEMORY_AUDIT_WINDOW_DAYS=7 bash "$AUDIT" >/dev/null 2>&1; }

printf -- '- ok -> luna [[n]]\n' > "$MEM/MEMORY.md"

jq -nc --arg ts "$NOW" '{ts:$ts,event:"deny",hash:"abc123",excerpt:"rtk masks gitleaks blocks"}' > "$SB/capture.jsonl"
run; assert_rc "orphaned deny flagged" 1 "$?"

printf 'rtk masks gitleaks blocks — always confirm a sha.\n' > "$VAULT/himmel-harness-gotchas.md"
run; assert_rc "landed deny clean" 0 "$?"

: > "$SB/capture.jsonl"
printf -- '- [Routed fact](fact-1.md) — hook\n' > "$MEM/MEMORY.md"
printf 'body\n' > "$MEM/fact-1.md"
printf 'body\n' > "$MEM/fact-2.md"
printf 'body\n' > "$MEM/fact-3.md"
run; assert_rc "orphan topic file flagged" 1 "$?"
rm -f "$MEM"/fact-*.md
printf -- '- ok -> luna [[n]]\n' > "$MEM/MEMORY.md"

{ jq -nc --arg ts "$NOW" '{ts:$ts,event:"write",lines_delta:3}'
  jq -nc --arg ts "$NOW" '{ts:$ts,event:"write",lines_delta:4}'; } > "$SB/capture.jsonl"
run; assert_rc "line-growth tripwire flagged" 1 "$?"

printf 'the pruned-worktree ../../ trap — capture the patch first.\n' > "$VAULT/t.md"
jq -nc --arg ts "$NOW" '{ts:$ts,event:"deny",hash:"d1",excerpt:"pruned-worktree ../../ trap"}' > "$SB/capture.jsonl"
run; assert_rc "regex-metachar excerpt matched literally" 0 "$?"

jq -nc --arg ts "$NOW" '{ts:$ts,event:"deny",hash:"x",excerpt:"unresolvable substrate fact"}' > "$SB/capture.jsonl"
HOME="" USERPROFILE="" LUNA_VAULT_PATH="" MEMORY_CAPTURE_LOG="$SB/capture.jsonl" MEMDIR="$MEM" MEMORY_AUDIT_SKIP_QMD=1 \
    bash "$AUDIT" >/dev/null 2>&1
assert_rc "substrate-unresolvable WARN flagged" 1 "$?"

old_ts="$(jq -r '(now - 30*24*3600)|gmtime|strftime("%Y-%m-%dT%H:%M:%SZ")')"
jq -nc --arg ts "$old_ts" '{ts:$ts,event:"deny",hash:"o",excerpt:"ancient un-landed fact"}' > "$SB/capture.jsonl"
run; assert_rc "out-of-window deny aged out (clean)" 0 "$?"

: > "$SB/capture.jsonl"
rm -f "$MEM/MEMORY.md"
printf 'body\n' > "$MEM/orphan-when-no-index.md"
run; assert_rc "missing index + topic file = orphan flagged" 1 "$?"

noncmd_err="$SB/noncmd.err"
( cd "$SB" && env -u MEMDIR MEMORY_CAPTURE_LOG="$SB/capture.jsonl" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" >/dev/null 2>"$noncmd_err" )
noncmd_rc=$?
assert_rc "non-repo cwd fails loudly (no MEMDIR)" 2 "$noncmd_rc"
if grep -q 'not inside a git repo' "$noncmd_err"; then
    echo "PASS non-repo cwd diagnostic present"
else
    echo "FAIL non-repo cwd diagnostic present (stderr: $(cat "$noncmd_err"))"
    FAILED=1
fi

fb_repo="$SB/fb-repo"; git init -q "$fb_repo"
fb_bin="$SB/fb-bin"; mkdir -p "$fb_bin"
real_git="$(command -v git)"
cat > "$fb_bin/git" <<STUBEOF
#!/usr/bin/env bash
case " \$* " in
  *" --path-format=absolute "*) exit 1 ;;
esac
exec "$real_git" "\$@"
STUBEOF
chmod +x "$fb_bin/git"
fb_err="$SB/fb.err"
mkdir -p "$SB/.claude/projects/$(cd "$fb_repo" && pwd -P | sed 's/[^A-Za-z0-9]/-/g')/memory"
( cd "$fb_repo" && PATH="$fb_bin:$PATH" env -u MEMDIR -u CLAUDE_CONFIG_DIR MEMORY_CAPTURE_LOG="$SB/capture.jsonl" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" >/dev/null 2>"$fb_err" )
fb_rc=$?
if grep -q 'not inside a git repo' "$fb_err"; then
    echo "FAIL git<2.31 fallback derives MEMDIR (stderr: $(cat "$fb_err"))"
    FAILED=1
else
    assert_rc "git<2.31 fallback derives MEMDIR (clean run)" 0 "$fb_rc"
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
NOTICE="$HERE/../hooks/memory-index-state-notice.sh"
GUARD="$HERE/../hooks/guard-memory-capture.sh"
LIB="$HERE/../lib/memory-slug.sh"

assert_has() { if grep -qF -- "$2" <<< "$3"; then echo "PASS $1"; else echo "FAIL $1 (missing: $2)"; FAILED=1; fi; }
assert_lacks() { if grep -qF -- "$2" <<< "$3"; then echo "FAIL $1 (unexpected: $2)"; FAILED=1; else echo "PASS $1"; fi; }
st() {
    local d="$1"; shift
    ST_OUT="$(MEMORY_CAPTURE_LOG="$SB/none.jsonl" MEMDIR="$d" LUNA_VAULT_PATH="${ST_VAULT-$VAULT}" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" "$@" 2>&1)"; ST_RC=$?
}
ms() { rm -rf "$SB/s-$1"; mkdir -p "$SB/s-$1"; printf '%s' "$SB/s-$1"; }
fill() { printf '%*s' "$1" '' | tr ' ' a; }

D="$(ms a0)"; printf -- '- [a](a.md) — h\n' > "$D/MEMORY.md"; printf 'body\n' > "$D/a.md"
st "$D" --structure; assert_rc "A0 clean fixture exits 0" 0 "$ST_RC"

D="$(ms a1)"; printf -- '- [big](big.md) — h\n- [edge](edge.md) — h\n' > "$D/MEMORY.md"
fill 8193 > "$D/big.md"; fill 8192 > "$D/edge.md"
st "$D" --structure
assert_rc "A1 over-cap exits 1" 1 "$ST_RC"
assert_has "A1 8193B flagged" "TOPIC CAP: big.md" "$ST_OUT"
assert_lacks "A1 8192B not flagged" "TOPIC CAP: edge.md" "$ST_OUT"

D="$(ms a2)"
printf -- '- [hub](hub.md) — h\n- [[wl]]\n' > "$D/MEMORY.md"
printf 'see [sub](sub.md)\n' > "$D/hub.md"; printf 'body\n' > "$D/sub.md"; printf 'body\n' > "$D/wl.md"; printf 'body\n' > "$D/lone.md"
st "$D" --structure
assert_has "A2 unreachable file flagged" "UNREACHABLE: lone.md" "$ST_OUT"
assert_lacks "A2 hub sub-file not flagged" "UNREACHABLE: sub.md" "$ST_OUT"
assert_lacks "A2 wikilink-reached file not flagged" "UNREACHABLE: wl.md" "$ST_OUT"
assert_lacks "A2 hub itself not flagged" "UNREACHABLE: hub.md" "$ST_OUT"

D="$(ms a3)"
# shellcheck disable=SC2016  # backticks are literal fixture text
{ printf -- '- [hub](hub.md) — h\n'
  printf -- '- inline `[x](ticked.md)` and `[[ticked-wiki]]` ignored\n'
  printf -- '- [dead](gone.md) — h\n'
  printf -- '- [[nowhere]] [[vaultnote]] [[hub#sec|alias]]\n'
  printf '```\n[f](fenced-gone.md) [[fenced-nowhere]]\n```\n'; } > "$D/MEMORY.md"
printf 'body\n' > "$D/hub.md"; printf 'v\n' > "$VAULT/vaultnote.md"
st "$D" --structure
assert_rc "A3 dead links exit 1" 1 "$ST_RC"
assert_has "A3 dead markdown link flagged" "DEAD LINK: MEMORY.md -> gone.md" "$ST_OUT"
assert_has "A3 dead wikilink flagged" "DEAD WIKILINK: MEMORY.md [[nowhere]]" "$ST_OUT"
assert_lacks "A3 vault note resolves a wikilink" "[[vaultnote]]" "$ST_OUT"
assert_lacks "A3 heading/alias wikilink to a store file resolves" "[[hub" "$ST_OUT"
assert_lacks "A3 backticked link ignored" "ticked" "$ST_OUT"
assert_lacks "A3 fenced link ignored" "fenced" "$ST_OUT"
ST_VAULT="" st "$D" --structure
assert_rc "A3 --structure with no resolvable vault exits 2" 2 "$ST_RC"
ST_VAULT="" st "$D"
assert_has "A3 plain audit WARNs without a vault" "WARN" "$ST_OUT"
assert_rc "A3 plain audit WARN is not a finding" 0 "$ST_RC"

D="$(ms a4)"; printf -- '- [old](old.md) — h\n- [new](new.md) — h\n- [none](none.md) — h\n' > "$D/MEMORY.md"
printf -- '---\nname: old\nmetadata:\n  type: user\n  modified: 2020-01-01\n---\nbody\n' > "$D/old.md"
printf -- '---\nname: new\nmetadata:\n  type: user\n  modified: %s\n---\nbody\n' "$(date -u +%Y-%m-%d)" > "$D/new.md"
printf 'body\n' > "$D/none.md"
st "$D" --structure
assert_rc "A4 stale/unknown never change the exit code" 0 "$ST_RC"
assert_has "A4 old modified WARNs" "STALE: old.md" "$ST_OUT"
assert_lacks "A4 fresh modified silent" "STALE: new.md" "$ST_OUT"
assert_has "A4 missing modified prints unknown" "unknown" "$ST_OUT"

D="$(ms a4crlf)"; printf -- '- [crlf](crlf.md) — h\n' > "$D/MEMORY.md"
printf -- '---\r\nname: crlf\r\nmetadata:\r\n  type: user\r\n  modified: 2020-01-01\r\n---\r\nbody\r\n' > "$D/crlf.md"
st "$D" --structure
assert_has "A4 a CRLF note's modified parses" "STALE: crlf.md modified 2020-01-01" "$ST_OUT"
assert_lacks "A4 a CRLF note is not unknown" "unknown" "$ST_OUT"

D="$(ms a5)"; printf -- '- [inv](inv.md) — h\n' > "$D/MEMORY.md"
{ printf '\377\376 [d](dead-inv.md)\n'; fill 9000; } > "$D/inv.md"
st "$D" --structure
assert_has "A5 invalid UTF-8 file sized" "TOPIC CAP: inv.md" "$ST_OUT"
assert_has "A5 invalid UTF-8 file scanned" "DEAD LINK: inv.md -> dead-inv.md" "$ST_OUT"

D="$(ms a6a)"; i=0; while [ "$i" -lt 61 ]; do printf -- '- directive %s\n' "$i"; i=$((i+1)); done > "$D/MEMORY.md"
st "$D" --structure; assert_has "A6 61 pointer lines flagged" "LOAD LIMIT" "$ST_OUT"
D="$(ms a6b)"; i=0; while [ "$i" -lt 60 ]; do printf -- '- directive %s\n' "$i"; i=$((i+1)); done > "$D/MEMORY.md"
st "$D" --structure; assert_rc "A6 60 pointer lines pass" 0 "$ST_RC"
D="$(ms a6c)"; i=0; while [ "$i" -lt 201 ]; do printf 'line %s\n' "$i"; i=$((i+1)); done > "$D/MEMORY.md"
st "$D" --structure; assert_has "A6 201 lines flagged" "LOAD LIMIT" "$ST_OUT"
D="$(ms a6d)"; i=0; while [ "$i" -lt 200 ]; do printf 'line %s\n' "$i"; i=$((i+1)); done > "$D/MEMORY.md"
st "$D" --structure; assert_rc "A6 200 lines pass" 0 "$ST_RC"

em=""; i=0; while [ "$i" -lt 198 ]; do em="${em}—"; i=$((i+1)); done
D="$(ms a7a)"; printf -- '- %s\n' "$em" > "$D/MEMORY.md"
st "$D" --structure; assert_rc "A7 200-char em-dash line passes" 0 "$ST_RC"
D="$(ms a7b)"; printf -- '- %s—\n' "$em" > "$D/MEMORY.md"
st "$D" --structure; assert_has "A7 201-char line flagged" "LINE DISCIPLINE" "$ST_OUT"

D="$(ms a10)"
printf -- '- [t](api-token.md) — h\n- [p](plain.md) — h\n- [l](linked.md) — h\n' > "$D/MEMORY.md"
{ printf '[x](sentinel-dead-a10.md)\n'; fill 9000; } > "$D/api-token.md"; chmod 000 "$D/api-token.md"
printf -- '---\nmetadata:\n  modified: %s\n---\nbody\n' "$(date -u +%Y-%m-%d)" > "$D/plain.md"
printf '[x](sentinel-symlink-a10.md)\n' > "$SB/a10-target"; ln -s "$SB/a10-target" "$D/linked.md"
st "$D" --structure
assert_rc "A10 an unreadable secret-named note is never opened (exit 0)" 0 "$ST_RC"
assert_has "A10 the secret-named note is counted" "skipped-sensitive=1" "$ST_OUT"
assert_lacks "A10 nothing from the secret-named note or the symlink target" "sentinel" "$ST_OUT"
assert_lacks "A10 an unopened note is not listed as modified unknown" "modified unknown" "$ST_OUT"
chmod 600 "$D/api-token.md"

D="$(ms a11)"; printf -- '[x](sentinel-index-a11.md)\n' > "$SB/a11-target"; ln -s "$SB/a11-target" "$D/MEMORY.md"
st "$D" --structure
assert_rc "A11 a symlinked MEMORY.md is not followed (exit 2)" 2 "$ST_RC"
assert_lacks "A11 nothing from the symlink target" "sentinel" "$ST_OUT"

st "$SB/no-such-store" --structure; assert_rc "A8 --structure on a missing dir exits 2" 2 "$ST_RC"
st "$SB/no-such-store"; assert_rc "A8 plain audit on a missing dir exits 2" 2 "$ST_RC"

R="$SB/a.b_c/repo"; mkdir -p "$R"; git init -q "$R"; R="$(cd "$R" && pwd -P)"
exp="$SB/.claude/projects/$(printf '%s' "$R" | sed 's/[^A-Za-z0-9]/-/g')/memory"; mkdir -p "$exp"
i=0; while [ "$i" -lt 61 ]; do printf -- '- directive %s\n' "$i"; i=$((i+1)); done > "$exp/MEMORY.md"
n_out="$(cd "$R" && env -u MEMDIR -u CLAUDE_CONFIG_DIR -u CLAUDE_PROJECT_DIR bash "$NOTICE" </dev/null 2>&1)"
a_out="$(cd "$R" && env -u MEMDIR -u CLAUDE_CONFIG_DIR MEMORY_AUDIT_SKIP_QMD=1 LUNA_VAULT_PATH="$VAULT" bash "$AUDIT" --structure 2>&1)"
assert_has "A9 notice slug" "file: $exp/MEMORY.md" "$n_out"
assert_has "A9 audit slug" "store: $exp" "$a_out"
lib_slug="$(bash -c '. "$1" && memory_slug "$2"' _ "$LIB" "$R" 2>/dev/null)"
assert_rc "A9 lib slug equals the notice slug" 0 "$([ "$lib_slug" = "$(printf '%s' "$R" | sed 's/[^A-Za-z0-9]/-/g')" ] && echo 0 || echo 1)"

pin() { grep -oE '\$\{'"$2"':-[0-9]+\}' "$1" | head -1 | sed -E 's/.*:-([0-9]+)\}/\1/'; }
for kv in MEMORY_LINE_CEIL=60 MEMORY_TOPIC_MAX=8192 MEMORY_LINE_MAX=200 MEMORY_BUDGET_BYTES=24400; do
    k="${kv%=*}"; want="${kv#*=}"
    for f in "$GUARD" "$NOTICE" "$AUDIT"; do
        got="$(pin "$f" "$k")"
        case "$f" in
            "$GUARD") [ -z "$got" ] && continue ;;
        esac
        assert_rc "A10 pin $k default $want in $(basename "$f")" 0 "$([ "$got" = "$want" ] && echo 0 || echo 1)"
    done
done

ll() { LL_OUT="$(MEMDIR="$1" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$2" 2>/dev/null)"; LL_RC=$?; }
SN="$SB/ll-snap"; LV="$SB/ll-live"
mk() { rm -rf "$SN" "$LV"; mkdir -p "$SN" "$LV"; }
mk
printf -- '---\nname: a\n---\nkeep\n\ndrop me\n' > "$SN/a.md"; printf -- '---\nname: other\n---\nkeep\n' > "$LV/a.md"
ll "$LV" "$SN"
assert_rc "L1 a dropped line exits 1" 1 "$LL_RC"
assert_rc "L1 prints exactly the dropped line" 0 "$([ "$LL_OUT" = "drop me" ] && echo 0 || echo 1)"
mk; printf 'dup\n' > "$SN/f1.md"; printf 'dup\n' > "$SN/f2.md"; printf 'dup\n' > "$LV/f1.md"
ll "$LV" "$SN"
assert_rc "L2 one dropped copy prints once" 0 "$([ "$LL_OUT" = "dup" ] && echo 0 || echo 1)"
mk; printf 'moved line\n' > "$SN/a.md"; printf 'moved line\n' > "$LV/b.md"
ll "$LV" "$SN"
assert_rc "L3 a moved line exits 0" 0 "$LL_RC"
assert_rc "L3 a moved line prints nothing" 0 "$([ -z "$LL_OUT" ] && echo 0 || echo 1)"
mk; printf 'the old whole line\n' > "$SN/a.md"; printf 'the old whole line edited\n' > "$LV/a.md"
ll "$LV" "$SN"
assert_rc "L4 a partial edit prints the whole old line" 0 "$([ "$LL_OUT" = "the old whole line" ] && echo 0 || echo 1)"
ll "$LV" "$SB/no-such-snap"; assert_rc "L5 missing snapshot dir exits 2" 2 "$LL_RC"
FB="$SB/failbin"; mkdir -p "$FB"; printf '#!/bin/sh\nexit 1\n' > "$FB/awk"; chmod +x "$FB/awk"
mk; printf 'x\n' > "$SN/a.md"; printf 'y\n' > "$LV/a.md"
LL_OUT="$(PATH="$FB:$PATH" MEMDIR="$LV" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$SN" 2>/dev/null)"; LL_RC=$?
assert_rc "L6 a failing reader exits 2" 2 "$LL_RC"
mk; printf 'x\n' > "$SN/a.md"; printf '{"n":1}\n' > "$LV/.capture-log.jsonl"
ll "$LV" "$SN"
assert_rc "L7 empty live store exits 1" 1 "$LL_RC"
mk; printf -- '---\r\nname: a\r\n---\r\nsame line\r\n' > "$SN/a.md"; printf -- '---\nname: a\n---\nsame line\n' > "$LV/a.md"
ll "$LV" "$SN"
assert_rc "L8 a CRLF to LF conversion loses nothing" 0 "$LL_RC"
lx() { LL_OUT="$(MEMDIR="$1" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$2" --explained "$3" 2>/dev/null)"; LL_RC=$?; }
OLDL='- [T3 hub](t3-hub.md) — old routing hooks'
NEWL='- [T3 hub](t3-hub.md) — sharper routing hooks'
EX="$SB/explained.txt"
mk; printf '%s\nkeep\n' "$OLDL" > "$SN/MEMORY.md"; printf '%s\nkeep\n' "$NEWL" > "$LV/MEMORY.md"
ll "$LV" "$SN"
assert_rc "E1 rewritten line with no explained file exits 1" 1 "$LL_RC"
printf '%s :: rewritten, hooks live in t3-hub.md\n' "$OLDL" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "E2 rewritten line with an entry exits 0" 0 "$LL_RC"
assert_rc "E2 prints nothing" 0 "$([ -z "$LL_OUT" ] && echo 0 || echo 1)"
printf 'gone fact\n' >> "$SN/MEMORY.md"
lx "$LV" "$SN" "$EX"
assert_rc "E3 an extra unexplained line still exits 1" 1 "$LL_RC"
assert_rc "E3 prints only the unexplained line" 0 "$([ "$LL_OUT" = "gone fact" ] && echo 0 || echo 1)"
printf '%s ::\n%s :: \n' "$OLDL" "gone fact" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "E4 an entry with no reason explains nothing" 1 "$LL_RC"
assert_rc "E4 both lines are printed" 0 "$([ "$LL_OUT" = "$(printf '%s\ngone fact' "$OLDL")" ] && echo 0 || echo 1)"
printf 'alpha :: beta\nalpha\n' >> "$SN/MEMORY.md"
printf 'gone fact :: dropped on purpose\n%s :: rewritten\nalpha :: beta :: rewritten\n' "$OLDL" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "E5 an entry never excuses its shorter prefix line" 1 "$LL_RC"
assert_rc "E5 only the prefix line is printed" 0 "$([ "$LL_OUT" = "alpha" ] && echo 0 || echo 1)"
lx "$LV" "$SN" "$SB/no-such-explained"
assert_rc "E6 a missing explained file exits 2" 2 "$LL_RC"
lx "$LV" "$SN" ""
assert_rc "E8 an empty explained operand exits 2" 2 "$LL_RC"

out_is() { assert_rc "$1" 0 "$([ "$LL_OUT" = "$2" ] && echo 0 || echo 1)"; }
PROJECT=HIMMEL; TICKET="$PROJECT-9001"
NOHOME="$SB/no-such-home.md"
SENS='sensitive-named note api-token.md: gone, changed or not comparable; not opened'
mk; printf 'keep\nadd the retry\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
printf 'add the retry :: open work\n' > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O1 open work with no home exits 1" 1 "$LL_RC"
out_is "O1 prints the line" "add the retry"
mk; printf 'keep\nalpha task\nbeta task\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
printf 'alpha task :: open work -> later\nbeta task :: open work -> %s\n' "$NOHOME" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O2 a word and a missing file are no home" 1 "$LL_RC"
out_is "O2 both lines are printed" "$(printf 'alpha task\nbeta task')"
mk; printf 'keep\nr1\nr2\nr3\nr4\nr5\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
printf 'add the retry\n' > "$SB/home.md"
{ printf 'r1 :: open work -> %s\n' "$TICKET"
  printf 'r2 :: open work -> %s \r\n' "$TICKET"
  printf 'r3 :: open work -> %s\n' "$SB/home.md"
  printf 'r4 :: open workshop notes, now in docs/x.md\n'
  printf 'r5 :: rewritten: open work goes to tickets\n'; } > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O3 a ticket key, a file with text and the right reasons exit 0" 0 "$LL_RC"
out_is "O3 prints nothing" ""
mk; printf 'keep\nalpha task\nbeta task\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
: > "$SB/empty-home.md"; mkdir -p "$SB/home-dir"
printf 'alpha task :: open work -> %s\nbeta task :: open work -> %s\n' "$SB/empty-home.md" "$SB/home-dir" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O5 an empty file and a folder are no home" 1 "$LL_RC"
out_is "O5 both lines are printed" "$(printf 'alpha task\nbeta task')"
mk; printf 'keep\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
printf 'kept text\nsentinel-o6\n' > "$SN/api-token.md"; printf 'kept text\n' > "$LV/api-token.md"; chmod 000 "$LV/api-token.md"
ll "$LV" "$SN"
assert_rc "O6 a shorter, unreadable secret-named note exits 1" 1 "$LL_RC"
out_is "O6 only its file name is printed" "$SENS"
printf '%s :: corrected by another session\n' "$SENS" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O6 an entry for the printed line exits 0" 0 "$LL_RC"
chmod 600 "$LV/api-token.md"
cp -p "$SN/api-token.md" "$LV/api-token.md"
ll "$LV" "$SN"
assert_rc "O6 an unchanged copy exits 0" 0 "$LL_RC"
sleep 1; printf 'kept text\nsentinel-06\n' > "$LV/api-token.md"
ll "$LV" "$SN"
assert_rc "O6 other text of the same size exits 1" 1 "$LL_RC"
out_is "O6 other text of the same size prints only the file name" "$SENS"
mk; printf 'keep\nadd the retry\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
printf 'add the retry :: pure status, dropped\n' > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O7 pure status is no reason" 1 "$LL_RC"
out_is "O7 prints the line" "add the retry"
GOOD='add the retry :: wrong: moved, now removed'
for why in 'open work -> later' "open work -> $NOHOME" 'pure status, dropped' ''; do
    printf 'add the retry :: %s\n%s\n' "$why" "$GOOD" > "$EX"
    lx "$LV" "$SN" "$EX"
    assert_rc "O8 refused entry first exits 1 ('$why')" 1 "$LL_RC"
    out_is "O8 refused entry first prints the line ('$why')" "add the retry"
    printf '%s\nadd the retry :: %s\n' "$GOOD" "$why" > "$EX"
    lx "$LV" "$SN" "$EX"
    assert_rc "O8 refused entry second exits 1 ('$why')" 1 "$LL_RC"
    out_is "O8 refused entry second prints the line ('$why')" "add the retry"
done
printf '%s\nadd the retry :: open work -> %s\n' "$GOOD" "$TICKET" > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O8 two good entries exit 0" 0 "$LL_RC"
mk; printf 'keep\nr1\nr2\nr3\nr4\nr5\nr6\nr7\n' > "$SN/a.md"; printf 'keep\n' > "$LV/a.md"
{ printf 'r1 :: pure-status, dropped\n'
  printf 'r2 :: pure  status\n'
  printf 'r3 :: open  work\n'
  printf 'r4 :: open\twork\n'
  printf 'r5 :: open_work\n'
  printf 'r6 :: wrong, open work\n'
  printf 'r7 :: history and open work\n'; } > "$EX"
lx "$LV" "$SN" "$EX"
assert_rc "O9 other spellings and a second place are refused" 1 "$LL_RC"
out_is "O9 all seven lines are printed" "$(printf 'r1\nr2\nr3\nr4\nr5\nr6\nr7')"
o9_err="$(MEMDIR="$LV" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$SN" --explained "$EX" 2>&1 >/dev/null)"
assert_has "O9 the summary counts the refused entries" "7 unexplained, 7 refused entries" "$o9_err"
O10S="$SB/o10-store"; mkdir -p "$O10S"
git -C "$O10S" init -q . && git -C "$O10S" config user.email fixture && git -C "$O10S" config user.name fixture
printf 'keep\n' > "$O10S/a.md"; printf 'sentinel-o10\n' > "$O10S/api-token.md"
git -C "$O10S" add -A && git -C "$O10S" commit -q -m "pre-pass slim"
o10_commit="$(git -C "$O10S" rev-parse HEAD)"
o10_bin="$SB/o10-bin"; mkdir -p "$o10_bin"
cat > "$o10_bin/git" <<STUBEOF
#!/usr/bin/env bash
case " \$* " in
  *" show "*":api-token.md "*) exit 1 ;;
esac
exec "$real_git" "\$@"
STUBEOF
chmod +x "$o10_bin/git"
LL_OUT="$(PATH="$o10_bin:$PATH" MEMDIR="$O10S" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$o10_commit" 2>/dev/null)"; LL_RC=$?
assert_rc "O10 a secret-named note is not taken out of a commit" 1 "$LL_RC"
out_is "O10 only its file name is printed" "$SENS"
LL_OUT="$(MEMDIR="$LV" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --explained "$EX" 2>/dev/null)"; LL_RC=$?
assert_rc "E7 --explained without --lost-lines exits 2" 2 "$LL_RC"

PP="$SB/prepass-store"; mkdir -p "$PP"
git -C "$PP" init -q . && git -C "$PP" config user.email t@example.invalid && git -C "$PP" config user.name t
printf -- '- [Hub](hub.md) — keep\n- old fact line\n' > "$PP/MEMORY.md"; printf 'hub body\n' > "$PP/hub.md"
git -C "$PP" add -A && git -C "$PP" commit -q -m "pre-pass slim"
PPC="$(git -C "$PP" rev-parse HEAD)"
ll "$PP" "$PPC"
assert_rc "P1 unchanged store vs its pre-pass commit exits 0" 0 "$LL_RC"
assert_rc "P1 prints nothing" 0 "$([ -z "$LL_OUT" ] && echo 0 || echo 1)"
printf -- '- [Hub](hub.md) — keep\n' > "$PP/MEMORY.md"
ll "$PP" "$PPC"
assert_rc "P2 a dropped line against the pre-pass commit exits 1" 1 "$LL_RC"
assert_rc "P2 prints the dropped line" 0 "$([ "$LL_OUT" = "- old fact line" ] && echo 0 || echo 1)"
rm -f "$PP/hub.md"
ll "$PP" "$PPC"
assert_rc "P3 a deleted topic file's lines are lost too" 1 "$LL_RC"
assert_rc "P3 the deleted file's line is printed" 0 "$([ "$LL_OUT" = "$(printf '%s\n%s' '- old fact line' 'hub body')" ] && echo 0 || echo 1)"
printf 'accent body\n' > "$PP/café.md"; git -C "$PP" add -A; git -C "$PP" commit -q -m two
PPC2="$(git -C "$PP" rev-parse HEAD)"
ll "$PP" "$PPC2"
assert_rc "P6 a non-ASCII topic name is read from the commit" 0 "$LL_RC"
assert_rc "P6 prints nothing for an unchanged store" 0 "$([ -z "$LL_OUT" ] && echo 0 || echo 1)"
rm -f "$PP/café.md"
ll "$PP" "$PPC2"
assert_rc "P6 dropping the non-ASCII topic file is reported" 1 "$LL_RC"
mkdir -p "$PP/sub"
ll "$PP/sub" "$PPC"
assert_rc "P7 a commit of an enclosing repo exits 2" 2 "$LL_RC"
ll "$PP" "no-such-commit"
assert_rc "P4 an unknown base exits 2" 2 "$LL_RC"
ll "$LV" "$PPC"
assert_rc "P5 a commit that is not in the store's repo exits 2" 2 "$LL_RC"

OTHER="$SB/other-repo"; mkdir -p "$OTHER"
git -C "$OTHER" init -q . && git -C "$OTHER" config user.email t@example.invalid && git -C "$OTHER" config user.name t
printf 'other\n' > "$OTHER/o.md"; git -C "$OTHER" add -A && git -C "$OTHER" commit -q -m other-seed
printf 'hub body\n' > "$PP/hub.md"
for gv in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; do
    case "$gv" in
        GIT_DIR) gval="$OTHER/.git" ;;
        GIT_WORK_TREE) gval="$OTHER" ;;
        GIT_INDEX_FILE) gval="$OTHER/.git/index" ;;
    esac
    printf -- '- [Hub](hub.md) — keep\n' > "$PP/MEMORY.md"
    LL_OUT="$(env "$gv=$gval" MEMDIR="$PP" LUNA_VAULT_PATH="$VAULT" MEMORY_AUDIT_SKIP_QMD=1 bash "$AUDIT" --lost-lines "$PPC" 2>/dev/null)"; LL_RC=$?
    assert_rc "G1 --lost-lines with $gv exported at another repo exits 1" 1 "$LL_RC"
    assert_rc "G1 $gv: prints the dropped line from the store's commit" 0 "$([ "$LL_OUT" = "- old fact line" ] && echo 0 || echo 1)"
done

exit "$FAILED"
