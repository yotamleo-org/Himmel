#!/usr/bin/env bash
# Tests for phi-read-mark.sh (PostToolUse and PostToolUseFailure): a tool call that
# touches a path under a .salus-marked or PHI-listed root writes
# ~/.himmel/phi-taint/<session_id>. Every row runs under a temp HOME with synthetic
# fixtures; no real salus or PHI path is read.
# Usage: bash scripts/hooks/test-phi-read-mark.sh
set -uo pipefail
unset CLAUDE_GLM_CONFIG_DIR

REPO_ROOT="$(git rev-parse --show-toplevel)"
PLUG="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks"
HOOK="$PLUG/phi-read-mark.sh"
CODEX_HOOK="$REPO_ROOT/scripts/hooks/phi-read-mark.sh"

# shellcheck source=../lib/timeout-bin.sh
. "$REPO_ROOT/scripts/lib/timeout-bin.sh"
_timeout_bin_resolve

PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/phi-read-mark-test.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

cat > "$tmp/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$tmp/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$tmp/lang-probe.sh" LANG_SEEN="$tmp/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$tmp/lang-seen")|"
done
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then pass "14008 every check starts with a language"; else fail "14008 every check starts with a language" "$lang_seen"; fi

H="$tmp/home"
VAULT="$tmp/salus-vault"
CHECKOUT="$tmp/himmel"
PHI="$tmp/phi-root"
mkdir -p "$H" "$VAULT/notes" "$CHECKOUT/scripts" "$PHI"
: > "$VAULT/.salus"
printf 'synthetic\n' > "$VAULT/notes/visit.md"
printf 'readme\n' > "$CHECKOUT/README.md"
printf 'synthetic\n' > "$PHI/chart.md"
ln -s "$VAULT/notes" "$CHECKOUT/alias"

post() { jq -cn --arg s "$1" --arg t "$2" --argjson i "$3" --arg e "${4:-PostToolUse}" --arg c "$CHECKOUT" '{session_id:$s,hook_event_name:$e,tool_name:$t,cwd:$c,tool_input:$i,tool_response:{}}'; }
bash_in() { jq -cn --arg c "$1" '{command:$c}'; }
run() {
    local sh="$1" in="$2"; shift 2
    printf '%s' "$in" | env HOME="$H" "$@" bash "$sh" >/dev/null 2>"$tmp/err"
    RC=$?
    ERR=$(cat "$tmp/err")
}
marked() { [ -e "$H/.himmel/phi-taint/$1" ]; }
expect_mark() { if marked "$1" && [ "$RC" = 0 ]; then pass "$2"; else fail "$2" "rc=$RC err=$ERR"; fi; }
expect_none() { if ! marked "$1" && [ "$RC" = "${3:-0}" ]; then pass "$2"; else fail "$2" "rc=$RC marked=$(marked "$1" && echo yes || echo no) err=$ERR"; fi; }

echo "== salus marker: Read, Grep, Glob, NotebookRead =="
run "$HOOK" "$(post sRead Read "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p}')")"
expect_mark sRead "a Read of a file under a .salus root marks the session"
run "$HOOK" "$(post sRel Grep '{"pattern":"x","path":"alias"}')"
expect_mark sRel "a Grep of a relative symlink into a .salus root marks (canonical path)"
run "$HOOK" "$(post sGlob Glob "$(jq -cn --arg p "$VAULT/**/*.md" '{pattern:$p}')")"
expect_mark sGlob "a Glob whose absolute pattern starts under a .salus root marks"
run "$HOOK" "$(post sNb NotebookRead "$(jq -cn --arg p "$VAULT/notes/n.ipynb" '{notebook_path:$p}')")"
expect_mark sNb "a NotebookRead under a .salus root marks"
run "$HOOK" "$(post sFail Read "$(jq -cn --arg p "$VAULT/notes/missing.md" '{file_path:$p}')" PostToolUseFailure)"
expect_mark sFail "a failed Read under a .salus root marks (PostToolUseFailure)"

echo "== salus marker: Bash and Monitor command text =="
run "$HOOK" "$(post sCat Bash "$(bash_in "cat $VAULT/notes/visit.md")")"
expect_mark sCat "a Bash cat of an absolute path under a salus root marks the session"
run "$HOOK" "$(post sQ Bash "$(bash_in "wc -l '$VAULT/notes/visit.md'|sort")")"
expect_mark sQ "a quoted absolute path before a pipe marks"
run "$HOOK" "$(post sEq Bash "$(bash_in "tool --in=$VAULT/notes")")"
expect_mark sEq "an absolute path after = marks"
SPACED="$tmp/patient records"
mkdir -p "$SPACED"; : > "$SPACED/.salus"
run "$HOOK" "$(post sDq Bash "$(bash_in "cat \"$SPACED/chart.md\"")")"
expect_mark sDq "a double-quoted absolute path holding a space marks"
run "$HOOK" "$(post sSq Bash "$(bash_in "head -1 '$SPACED/chart.md'")")"
expect_mark sSq "a single-quoted absolute path holding a space marks"
run "$HOOK" "$(post sBs Bash "$(bash_in "cat ${SPACED// /\\ }/chart.md")")"
expect_mark sBs "a backslash-escaped space in an absolute path marks"
DEEP="$tmp/deep root"
mkdir -p "$DEEP/notes"; : > "$DEEP/notes/.salus"
run "$HOOK" "$(post sPart Bash "$(bash_in "cat \"$DEEP\"/notes/chart.md")")"
expect_mark sPart "a quoted prefix joined to an unquoted tail is checked as one path"
PUNCT="$tmp/patient,records=a:b"
mkdir -p "$PUNCT"; : > "$PUNCT/.salus"
run "$HOOK" "$(post sPunct Bash "$(bash_in "cat '$PUNCT/chart.md'")")"
expect_mark sPunct "a quoted path holding , = and : is checked whole"
run "$HOOK" "$(post sEsc Bash "$(bash_in "echo don\\'t; cat $VAULT/notes/visit.md")")"
expect_mark sEsc "an escaped quote outside quotes does not hide a later path"
run "$HOOK" "$(post sDqEsc Bash "$(bash_in "echo \"say \\\"hi\\\"\"; cat $VAULT/notes/visit.md")")"
expect_mark sDqEsc "an escaped double quote inside double quotes does not hide a later path"
run "$HOOK" "$(post sSub Bash "$(bash_in "echo \"\$(cat $VAULT/notes/visit.md)\"")")"
expect_mark sSub "a path inside a double-quoted command substitution marks"
BSL="$tmp/patient\\records"
mkdir -p "$BSL"; : > "$BSL/.salus"
run "$HOOK" "$(post sBsl Bash "$(bash_in "cat \"$BSL/chart.md\"")")"
expect_mark sBsl "a backslash before an ordinary character inside double quotes stays in the path"
NL='
'
run "$HOOK" "$(post sCont Bash "$(bash_in "cat \"$tmp/sal\\${NL}us-vault/notes/visit.md\"")")"
expect_mark sCont "a backslash-newline inside a quoted path marks"
run "$HOOK" "$(post sContU Bash "$(bash_in "cat $tmp/sal\\${NL}us-vault/notes/visit.md")")"
expect_mark sContU "a backslash-newline inside an unquoted path marks"
run "$HOOK" "$(post sAnsi Bash "$(bash_in "cat \$'$tmp/sal\\x75s-vault/notes/visit.md'")")"
expect_mark sAnsi "an ANSI-C quoted string marks"
run "$HOOK" "$(post sLoc Bash "$(bash_in "cat \$\"$tmp/sal\"us-vault/notes/visit.md")")"
expect_mark sLoc "a locale-quoted string marks"
run "$HOOK" "$(post sLocNl Bash "$(bash_in "cat \$\\${NL}\"$tmp/sal\"us-vault/notes/visit.md")")"
expect_mark sLocNl "a backslash-newline between \$ and a double quote marks"
run "$HOOK" "$(post sAnsiNl Bash "$(bash_in "cat \$\\${NL}'$tmp/sal\\x75s-vault/notes/visit.md'")")"
expect_mark sAnsiNl "a backslash-newline between \$ and a single quote marks"
run "$HOOK" "$(post sMon Monitor "$(bash_in "tail -f $VAULT/notes/visit.md")")"
expect_mark sMon "a Monitor command naming a salus path marks"

echo "== salus marker: paths relative to the command's folder =="
in_folder() { jq -cn --arg s "$1" --arg c "$2" --arg x "$3" '{session_id:$s,hook_event_name:"PostToolUse",tool_name:"Bash",cwd:$c,tool_input:{command:$x},tool_response:{}}'; }
mkdir -p "$H/private"; : > "$H/private/.salus"; : > "$H/private/note.md"
run "$HOOK" "$(post sRlink Bash "$(bash_in "cat alias/visit.md")")"
expect_mark sRlink "a relative path through a link into a salus root marks"
run "$HOOK" "$(post sRbare Bash "$(bash_in "ls alias")")"
expect_mark sRbare "a relative name without a slash marks"
run "$HOOK" "$(post sRup Bash "$(bash_in "cat ../salus-vault/notes/visit.md")")"
expect_mark sRup "a relative path with .. into a salus root marks"
run "$HOOK" "$(post sRgone Bash "$(bash_in "rm ../salus-vault/notes/removed.md")")"
expect_mark sRgone "a relative path to a file that is gone marks by its folder"
run "$HOOK" "$(post sRglob Bash "$(bash_in "cat ../salus-vault/notes/*.md")")"
expect_mark sRglob "a relative wildcard under a salus root marks"
run "$HOOK" "$(post sRglob1 Bash "$(bash_in "cat al*/visit.md")")"
expect_mark sRglob1 "a wildcard in the first part of a relative path marks"
run "$HOOK" "$(in_folder sRcwd "$VAULT/notes" "cat visit.md")"
expect_mark sRcwd "a bare file name in a salus folder marks"
run "$HOOK" "$(post sRtil Bash "$(bash_in "cat ~/private/note.md")")"
expect_mark sRtil "a path under ~ into a salus root marks"
run "$HOOK" "$(in_folder sRused "$VAULT/notes" "cat used.md && rm used.md")"
expect_mark sRused "a removing command in a salus folder marks, the bare file name being gone"
run "$HOOK" "$(in_folder sRmoved "$VAULT/notes" "head old.md; /bin/mv old.md /dev/null")"
expect_mark sRmoved "a moving command in a salus folder marks"
mkdir -p "$H/open/private"; : > "$H/open/private/.salus"
run "$HOOK" "$(in_folder sRtree "$H/open" "cat private/sub/visit.md; rm -r private/sub/")"
expect_mark sRtree "a path below a removed folder marks by what is left above it"
run "$HOOK" "$(in_folder sRwgone "$H/open" "cat priv*/gone.md && rm priv*/gone.md")"
expect_mark sRwgone "a file read and removed through a wildcard in a salus folder's name marks"
run "$HOOK" "$(in_folder sRwdeep "$H/open" "cat priv*/old/visit.md; rm -r priv*/old/")"
expect_mark sRwdeep "a folder read and removed one level below a wildcard marks"
mkdir -p "$H/clean/public"
run "$HOOK" "$(in_folder sRwclean "$H/clean" "rm pub*/old/x.log")"
expect_none sRwclean "a removing command with a wildcard over a public folder is not marked"
for i in $(seq 1 300); do mkdir -p "$H/wide/d$i"; : > "$H/wide/d$i/a.log"; : > "$H/wide/d1/$i.txt"; done
run "$HOOK" "$(in_folder sRwide "$H/wide" "cat */a.log")"
expect_mark sRwide "a wildcard over more folders than the limit marks"
run "$HOOK" "$(in_folder sRone "$H/wide" "cat d1/*.txt")"
expect_none sRone "a wildcard over many files of one folder is not marked"
: > "$VAULT/notes/report[final].md"
run "$HOOK" "$(in_folder sRbrackets "$VAULT/notes" "cat 'report[final].md'")"
expect_mark sRbrackets "a file name with brackets in a salus folder marks"
mkdir -p "$H/cases[2026]/private"; : > "$H/cases[2026]/private/.salus"; : > "$H/cases[2026]/private/note.md"
run "$HOOK" "$(in_folder sRcwdglob "$H/cases[2026]" "cat priv*/note.md")"
expect_mark sRcwdglob "a wildcard from a folder with brackets in its name marks"
mkdir -p "$H/logical"; ln -s "$VAULT/notes" "$H/logical/alias"
run "$HOOK" "$(in_folder sRdots "$H/logical/alias/.." "cat no*/visit.md")"
expect_mark sRdots "a wildcard from a folder reached through a link and .. marks"
run "$HOOK" "$(post sRslash Bash "$(bash_in "cat ~//priv*/note.md")")"
expect_mark sRslash "a wildcard after ~// is looked up under the home folder"
run "$HOOK" "$(post sRneg Bash "$(bash_in "cat README.md scripts/new.sh && git status; echo a/b *.md \$((2*3))")")"
expect_none sRneg "relative paths of himmel files only are not marked"
words=$(echo {1..400})
run "$HOOK" "$(post sRmany Bash "$(bash_in "echo $words")")"
expect_none sRmany "400 words that name no file are not marked"

echo "== PHI lists =="
mkdir -p "$H/.config/claude-glm"
printf '%s\n' "$PHI" > "$H/.config/claude-glm/phi-roots"
run "$HOOK" "$(post sList Read "$(jq -cn --arg p "$PHI/chart.md" '{file_path:$p}')")"
expect_mark sList "a Read under a phi-roots root marks"
run "$HOOK" "$(post sListB Bash "$(bash_in "cat $PHI/chart.md")")"
expect_mark sListB "a Bash cat under a phi-roots root marks"
run "$HOOK" "$(post sListGone Bash "$(bash_in "cat ../phi*/gone.md && mv ../phi*/gone.md /dev/null")")"
expect_mark sListGone "a file read and moved away through a wildcard from beside a phi-roots root marks"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$H/.config/claude-glm/phi-roots"
    run "$HOOK" "$(post sUnr Read "$(jq -cn --arg p "$CHECKOUT/README.md" '{file_path:$p}')")"
    expect_mark sUnr "an unreadable phi-roots list marks (decision rc 2)"
    chmod 600 "$H/.config/claude-glm/phi-roots"
fi

echo "== negative control: himmel-only reads are not marked =="
for row in "Read|$(jq -cn --arg p "$CHECKOUT/README.md" '{file_path:$p}')" \
           "Grep|{\"pattern\":\"x\",\"path\":\"scripts\"}" \
           "Glob|{\"pattern\":\"**/*.md\"}" \
           "Bash|$(bash_in "cat $CHECKOUT/README.md && ls $CHECKOUT/scripts")"; do
    run "$HOOK" "$(post sNeg "${row%%|*}" "${row#*|}")"
    expect_none sNeg "a ${row%%|*} of himmel files only is not marked"
done
run "$HOOK" "$(post sWrite Write "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p,content:"x"}')")"
expect_none sWrite "a tool outside Read, Grep, Glob, NotebookRead, Bash and Monitor is not checked"
# shellcheck disable=SC2016 # $V is command text the hook sees unexpanded
run "$HOOK" "$(post sVar Bash '{"command":"cat \"$V/notes/visit.md\""}')" V="$VAULT"
expect_none sVar "residual: a path built from a variable is not seen (a narrowing, not a boundary)"

echo "== few programs per call =="
mkdir -p "$tmp/count"
for prog in jq awk tr sort grep; do
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$prog" "$tmp/started" "$(type -P "$prog")" > "$tmp/count/$prog"
    chmod +x "$tmp/count/$prog"
done
: > "$tmp/started"
run "$HOOK" "$(post sFew Bash "$(bash_in "ls scripts")")" PATH="$tmp/count:$PATH"
started=$(LC_ALL=C sort "$tmp/started" | tr '\n' ' ')
if [ "$RC" = 0 ] && [ "$started" = "awk jq " ]; then pass "a harmless command starts jq once and awk once"; else fail "a harmless command starts jq once and awk once" "rc=$RC $started"; fi

echo "== fail direction =="
run "$HOOK" "$(post '../x' Read "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p}')")"
if [ "$RC" = 2 ] && [ ! -e "$H/.himmel/x" ]; then pass "an invalid session_id exits 2 and writes nothing"; else fail "an invalid session_id exits 2 and writes nothing" "rc=$RC"; fi
mkdir -p "$tmp/nolib"; cp "$HOOK" "$tmp/nolib/phi-read-mark.sh"
run "$tmp/nolib/phi-read-mark.sh" "$(post sNoLib Read "$(jq -cn --arg p "$CHECKOUT/README.md" '{file_path:$p}')")"
expect_mark sNoLib "a hook with no phi-egress-lib.sh beside it marks"
many=""; i=0; while [ "$i" -le 256 ]; do many="$many $CHECKOUT/f$i"; i=$((i+1)); done
run "$HOOK" "$(post sMany Bash "$(bash_in "ls$many")")"
expect_mark sMany "a command with more than 256 path words marks"
printf '%s\n' 'def type: "x";' > "$H/.jq"
run "$HOOK" "$(post sJq Read "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p}')")"
expect_mark sJq "a jq library in the home folder that redefines type changes nothing: the read marks"
rm -f "$H/.jq"

run "$HOOK" "$(post sTwo Read "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p}')"){}"
if [ "$RC" = 2 ]; then pass "a second document after the call is refused, not read as no call"; else fail "a second document after the call is refused, not read as no call" "rc=$RC"; fi
jq -cn --arg p "$VAULT/notes/visit.md" '{session_id:"sNl",tool_name:"Read",tool_input:{file_path:($p + "\n" * 200000)}}' > "$tmp/many-ends"
HOME="$H" "$_TIMEOUT_BIN" 15 bash "$HOOK" < "$tmp/many-ends" 2>"$tmp/err"; RC=$?; ERR=$(cat "$tmp/err")
expect_mark sNl "200000 line ends after a path do not hide it within the check's own 15 seconds"
mkdir -p "$H/bracket/listed"; : > "$H/bracket/["
printf '%s\n' "$H/bracket/listed" >> "$H/.config/claude-glm/phi-roots"
run "$HOOK" "$(in_folder sBra "$H/bracket" "[ -f x ] && echo y")"
expect_mark sBra "a file named [ in a folder above a listed root marks, as before"

echo "== the Codex-lane copy =="
if cmp -s "$HOOK" "$CODEX_HOOK"; then pass "scripts/hooks/phi-read-mark.sh is byte-identical to the plugin copy"; else fail "scripts/hooks/phi-read-mark.sh is byte-identical to the plugin copy"; fi
run "$CODEX_HOOK" "$(post sCodex Bash "$(bash_in "cat $VAULT/notes/visit.md")")"
expect_mark sCodex "the Codex-lane copy marks a Bash cat under a salus root"

echo "== wired: the plugin hooks.json commands =="
HOOKS_JSON="$PLUG/hooks.json"
for ev in PostToolUse PostToolUseFailure; do
    c=$(jq -r --arg e "$ev" '[.hooks[$e][]?.hooks[].command | select(contains("/hooks/phi-read-mark.sh\""))] | if length == 1 then .[0] else empty end' "$HOOKS_JSON")
    if [ -z "$c" ]; then fail "wired $ev command runs phi-read-mark.sh" "no single wired command"; continue; fi
    (cd "$tmp" && printf '%s' "$(post "sW$ev" Read "$(jq -cn --arg p "$VAULT/notes/visit.md" '{file_path:$p}')" "$ev")" \
        | env HOME="$H" CLAUDE_PLUGIN_ROOT="$REPO_ROOT/marketplace/plugins/himmel-ops" CLAUDE_PROJECT_DIR="$tmp" sh -c "$c" >/dev/null 2>"$tmp/err")
    RC=$?; ERR=$(cat "$tmp/err")
    expect_mark "sW$ev" "wired $ev command runs phi-read-mark.sh and marks"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
