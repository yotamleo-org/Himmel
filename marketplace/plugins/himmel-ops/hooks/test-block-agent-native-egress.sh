#!/usr/bin/env bash
# test-block-agent-native-egress.sh — suite for the PreToolUse egress guard on
# the hosted agent-native (Builder.io) MCP. The suite is the spec.
#
# Hermetic: every git fixture lives under a scratch dir and HOME points at a
# scratch dir, so the station's ~/.config/claude-glm lists and git config are
# never read.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/block-agent-native-egress.sh"
HOOKS_JSON="$HERE/hooks.json"
fail=0
pass=0

TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"

cat > "$TMP/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$TMP/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$TMP/lang-probe.sh" LANG_SEEN="$TMP/lang-seen" \
        bash "$SCRIPT" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$TMP/lang-seen")|"
done
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: 14008 every check starts with a language: got $lang_seen"; fi
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

mkrepo() {
    mkdir -p "$1"
    git -C "$1" -c init.defaultBranch=main init -q
    if [ -n "${2:-}" ]; then git -C "$1" remote add origin "$2"; fi
}

SALUS="$TMP/github/salus";           mkrepo "$SALUS" "git@github.com:someone/salus.git"
HIMMEL="$TMP/github/himmel";         mkrepo "$HIMMEL" "git@github.com:someone/Himmel.git"
REMOTE_ONLY="$TMP/github/clinic";    mkrepo "$REMOTE_ONLY" "https://github.com/someone/Salus-app.git"
MARKED="$TMP/github/plain";          mkrepo "$MARKED"; : > "$MARKED/.salus"
mkdir -p "$SALUS/src/app" "$MARKED/deep/dir"
PHI_ROOT="$TMP/phi/records"
mkdir -p "$PHI_ROOT" "$HOME/.config/claude-glm"

TOOL='mcp__plugin_builder-visual_agent-native-dispatch__generate'

payload() {
    jq -cn --arg t "$1" --arg c "$2" --arg p "$3" \
        '{session_id:"s",hook_event_name:"PreToolUse",cwd:$c,tool_name:$t,tool_input:{prompt:$p}}'
}

expect() {
    local want="$1" label="$2" input="$3" rc
    printf '%s' "$input" | bash "$SCRIPT" >/dev/null 2>"$TMP/err"
    rc=$?
    if [ "$rc" = "$want" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL: $label (want rc=$want, got rc=$rc): $(cat "$TMP/err")"
    fi
}

expect 2 "salus cwd -> agent-native call denied" \
    "$(payload "$TOOL" "$SALUS" "make a landing page")"
expect 0 "himmel cwd -> agent-native call allowed" \
    "$(payload "$TOOL" "$HIMMEL" "make a landing page")"

bashpayload() {
    jq -cn --arg c "$1" --arg m "$2" \
        '{session_id:"s",hook_event_name:"PreToolUse",cwd:$c,tool_name:"Bash",tool_input:{command:$m}}'
}
HF_CMD='higgsfield generate create gpt_image_2_5 --prompt "a product shot" --wait'
expect 2 "salus cwd -> higgsfield CLI call denied" \
    "$(bashpayload "$SALUS" "$HF_CMD")"
expect 2 "salus path in a higgsfield CLI call from a himmel cwd -> denied" \
    "$(bashpayload "$HIMMEL" 'higgsfield generate create seedance --image /home/x/github/salus/scan.png --wait')"
expect 0 "himmel cwd -> higgsfield CLI call allowed" \
    "$(bashpayload "$HIMMEL" "$HF_CMD")"
expect 2 "higgsfield after a chain in a salus cwd -> denied" \
    "$(bashpayload "$SALUS" 'cd out && Higgsfield auth login')"
expect 2 "upper-case HIGGSFIELD in a salus cwd -> denied" \
    "$(bashpayload "$SALUS" 'HIGGSFIELD model list --json')"
expect 2 "malformed JSON naming higgsfield -> denied" \
    '{"tool_name":"Bash","tool_input":{"command":"higgsfield generate create x"}, oops'
expect 2 "higgsfield spelled with a JSON unicode escape in a salus cwd -> denied" \
    '{"cwd":"'"$SALUS"'","tool_name":"Bash","tool_input":{"command":"\u0068iggsfield model list"}}'

BASH_BIN="$(command -v bash)"
EMPTY_BIN="$TMP/empty-bin"; mkdir -p "$EMPTY_BIN"
plain_in="$(bashpayload "$SALUS" 'git status --short')"
plain_rc=0
printf '%s' "$plain_in" | PATH="$EMPTY_BIN" "$BASH_BIN" "$SCRIPT" >/dev/null 2>"$TMP/err" || plain_rc=$?
if [ "$plain_rc" = 0 ] && [ ! -s "$TMP/err" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL: non-higgsfield Bash payload with an empty PATH (want rc=0, no stderr, got rc=$plain_rc): $(cat "$TMP/err")"
fi

expect 2 "subdir of a salus checkout -> denied (git toplevel)" \
    "$(payload "$TOOL" "$SALUS/src/app" "hello")"
expect 2 "repo whose origin remote names salus -> denied" \
    "$(payload "$TOOL" "$REMOTE_ONLY" "hello")"
expect 2 ".salus marker in an ancestor -> denied" \
    "$(payload "$TOOL" "$MARKED/deep/dir" "hello")"
mkdir -p "$TMP/data/salus-exports/batch" "$TMP/data/nogit-marked/sub" "$TMP/links"
: > "$TMP/data/nogit-marked/.salus"
ln -s "$TMP/data/salus-exports/batch" "$TMP/links/exports"
ln -s "$TMP/data/nogit-marked/sub" "$TMP/links/marked-sub"
expect 2 "cwd is a symlink into a dir whose real path names salus -> denied" \
    "$(payload "$TOOL" "$TMP/links/exports" "hello")"
expect 2 "cwd is a symlink into a .salus-marked tree -> denied" \
    "$(payload "$TOOL" "$TMP/links/marked-sub" "hello")"
expect 2 "himmel cwd, payload names a salus path -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "restyle $SALUS/src/app/page.tsx")"
expect 2 "himmel cwd, payload names salus in mixed case -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "port the SALUS intake form")"

printf '# comment\n  %s/  \n' "$PHI_ROOT" > "$HOME/.config/claude-glm/phi-roots"
expect 2 "himmel cwd, payload names a phi-roots path -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise $PHI_ROOT/patient.md")"
expect 2 "cwd under a phi-roots root -> denied" \
    "$(payload "$TOOL" "$PHI_ROOT" "hello")"
expect 0 "himmel cwd, unrelated payload with phi-roots configured -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "make a landing page")"
mkdir -p "$TMP/links"
ln -s "$PHI_ROOT" "$TMP/links/records-link"
expect 2 "cwd is a symlink into a phi-roots root -> denied (canonical cwd)" \
    "$(payload "$TOOL" "$TMP/links/records-link" "hello")"
ln -s "$PHI_ROOT" "$HIMMEL/records-alias"
expect 2 "himmel cwd, payload names a RELATIVE alias into a phi-roots root -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise records-alias/patient.md")"
printf '%s\n' 'def strings: empty;' > "$HOME/.jq"
expect 2 "the same payload with a jq library in the home folder that redefines strings -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise records-alias/patient.md")"
rm -f "$HOME/.jq"
expect 2 "himmel cwd, payload names an ABSOLUTE alias into a phi-roots root -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise $TMP/links/records-link/patient.md please")"
mkdir -p "$HIMMEL/src/app"
expect 0 "himmel cwd, payload names an ordinary relative path -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "restyle src/app/page.tsx and https://example.com/a/b")"
filler=""
i=0
while [ "$i" -lt 300 ]; do filler="$filler src/app/f$i.tsx"; i=$((i + 1)); done
expect 2 "PHI alias after more path-like tokens than the cap -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "restyle$filler then records-alias/patient.md")"
ten=""
i=0
while [ "$i" -lt 10 ]; do ten="$ten src/app/f$i.tsx"; i=$((i + 1)); done
expect 0 "himmel cwd, payload names 10 ordinary paths -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "restyle$ten")"
mkdir -p "$TMP/stubbin"
printf '#!/bin/sh\n[ $# -gt 0 ] && exit 1\nexec "%s"\n' "$(command -v cat)" > "$TMP/stubbin/cat"
chmod +x "$TMP/stubbin/cat"
PATH="$TMP/stubbin:$PATH" expect 2 "phi-roots list read fails after the readability check -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "make a landing page")"
chmod 000 "$HOME/.config/claude-glm/phi-roots"
if [ -r "$HOME/.config/claude-glm/phi-roots" ]; then
    pass=$((pass + 1))
else
    expect 2 "unreadable phi-roots list -> denied (fail closed)" \
        "$(payload "$TOOL" "$HIMMEL" "make a landing page")"
fi
chmod 600 "$HOME/.config/claude-glm/phi-roots"
printf '/\n' > "$HOME/.config/claude-glm/phi-roots"
expect 2 "phi-roots root of / -> every call denied" \
    "$(payload "$TOOL" "$HIMMEL" "make a landing page")"
rm -f "$HOME/.config/claude-glm/phi-roots"
ln -s "$TMP/nowhere/phi-roots" "$HOME/.config/claude-glm/egress-denylist"
expect 2 "dangling-symlink egress-denylist -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "make a landing page")"
rm -f "$HOME/.config/claude-glm/egress-denylist"

now_ms() {
    local n
    n=$(date +%s%N 2>/dev/null)
    case "$n" in ""|*[!0-9]*) echo $((SECONDS * 1000)) ;; *) echo $((n / 1000000)) ;; esac
}
expect_fast() {
    local want="$1" max_ms="$2" label="$3" file="$4" rc a b ms
    a=$(now_ms)
    if command -v timeout >/dev/null 2>&1; then
        timeout $((max_ms / 1000 + 10)) bash "$SCRIPT" < "$file" >/dev/null 2>"$TMP/err"
    else
        bash "$SCRIPT" < "$file" >/dev/null 2>"$TMP/err"
    fi
    rc=$?
    b=$(now_ms)
    ms=$((b - a))
    echo "timing: $label: rc=$rc in ${ms}ms"
    if [ "$rc" = "$want" ] && [ "$ms" -lt "$max_ms" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL: $label (want rc=$want under ${max_ms}ms, got rc=$rc in ${ms}ms): $(cat "$TMP/err")"
    fi
}
printf '%s\n' "$PHI_ROOT" > "$HOME/.config/claude-glm/phi-roots"
i=0
dense=""
while [ "$i" -lt 15000 ]; do dense="${dense}a/"; i=$((i + 1)); done
printf '%s' "$dense" | jq -Rsc --arg t "$TOOL" --arg c "$PHI_ROOT" \
    '{hook_event_name:"PreToolUse",cwd:$c,tool_name:$t,tool_input:{prompt:.}}' > "$TMP/dense.json"
expect_fast 2 2000 "30 KB dense a/ payload, cwd under a phi-roots root -> denied in under 2 s" "$TMP/dense.json"
head -c 1150000 /dev/urandom | base64 | tr -d '\nsS' | jq -Rsc --arg t "$TOOL" --arg c "$HIMMEL" \
    '{hook_event_name:"PreToolUse",cwd:$c,tool_name:$t,tool_input:{prompt:.}}' > "$TMP/b64.json"
expect_fast 2 5000 "1.5 MB base64 payload, himmel cwd -> denied (over the payload byte budget) in under 5 s" "$TMP/b64.json"
rm -f "$HOME/.config/claude-glm/phi-roots"

printf '%s\n' "$PHI_ROOT" > "$HOME/.config/claude-glm/phi-roots"
: > "$PHI_ROOT/patient.md"
mkdir -p "$HIMMEL/public"
: > "$HIMMEL/public/plain.md"
: > "$TMP/benign.md"
ln -s "$PHI_ROOT/patient.md" "$HIMMEL/public/alias.md"
ln -s "$TMP/benign.md" "$HIMMEL/public/benign-link.md"
mkdir -p "$TMP/jqstub"
# shellcheck disable=SC2016  # the stub's $@/$a must stay literal
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in *strings*) exit 1 ;; esac; done\nexec "%s" "$@"\n' "$(command -v jq)" > "$TMP/jqstub/jq"
chmod +x "$TMP/jqstub/jq"
PATH="$TMP/jqstub:$PATH" expect 2 "jq fails extracting the payload text -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "restyle src/app/page.tsx")"
LOCKED="$TMP/phi2/locked"
mkdir -p "$LOCKED"
printf '%s\n' "$LOCKED" > "$HOME/.config/claude-glm/phi-roots"
ln -s "$LOCKED" "$HIMMEL/locked-alias"
chmod 000 "$LOCKED"
if [ -x "$LOCKED" ]; then
    pass=$((pass + 1))
else
    expect 2 "alias to a mode-000 PHI root (cannot be canonicalized) -> denied (fail closed)" \
        "$(payload "$TOOL" "$HIMMEL" "summarise locked-alias/patients")"
fi
chmod 755 "$LOCKED"
printf '%s\n' "$PHI_ROOT" > "$HOME/.config/claude-glm/phi-roots"
longp="records-alias"
i=0
while [ "$i" -lt 2100 ]; do longp="$longp/."; i=$((i + 1)); done
expect 2 "alias path token over 4096 bytes -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "summarise $longp/patients")"
rep() { local s="" i=0; while [ "$i" -lt "$2" ]; do s="$s$1"; i=$((i + 1)); done; printf '%s' "$s"; }
b64=$(rep 'aGVsbG8/d29ybGQ+' 520)
expect 0 "8 KB data:image/png;base64 URI -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "use data:image/png;base64,$b64")"
expect 0 "raw 8 KB base64 blob with slashes -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "embed $b64")"
expect 0 "8 KB /9j/ JPEG base64 blob -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "embed /9j/4AAQSkZJRgABAQ$b64")"
expect 0 "minified JS line over 4096 bytes containing // -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "inline $(rep 'a="x";//c;' 400)")"
expect 0 "4.2 KB URL -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "see https://example.com/$(rep 'segment/' 540)")"
{ head -c 262000 /dev/zero | tr '\0' x; printf '%s' "/b records-alias/patient.md"; } \
    | jq -Rsc --arg t "$TOOL" --arg c "$HIMMEL" \
    '{hook_event_name:"PreToolUse",cwd:$c,tool_name:$t,tool_input:{prompt:.}}' > "$TMP/huge1.json"
expect_fast 2 3000 "262 KB no-slash first component then an alias token -> denied on the alias in under 3 s" "$TMP/huge1.json"
{ head -c 125000 /dev/zero | tr '\0' '('; printf '%s' "a/b records-alias/patient.md"; } \
    | jq -Rsc --arg t "$TOOL" --arg c "$HIMMEL" \
    '{hook_event_name:"PreToolUse",cwd:$c,tool_name:$t,tool_input:{prompt:.}}' > "$TMP/huge2.json"
expect_fast 2 3000 "125000 punctuation-wrapped token then an alias token -> denied on the alias in under 3 s" "$TMP/huge2.json"
EGRESS_HOOK_BUDGET_S=0 expect 2 "path token resolved past the wall-clock budget -> denied (fail closed)" \
    "$(payload "$TOOL" "$HIMMEL" "restyle src/app/page.tsx")"
EGRESS_HOOK_BUDGET_S=99 expect 0 "a budget override above 10 s is ignored (cannot raise it)" \
    "$(payload "$TOOL" "$HIMMEL" "restyle src/app/page.tsx")"
expect 2 "payload names a LEAF symlink to a file in a phi-roots root -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/alias.md")"
expect 2 "payload names a leaf symlink by its ABSOLUTE path -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise $HIMMEL/public/alias.md")"
expect 2 "bare leaf symlink token (no slash) in a cwd holding it -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md")"
expect 2 "bare leaf symlink token wrapped in punctuation -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise (alias.md), please")"
expect 2 "leaf symlink token with a trailing slash -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/alias.md/")"
expect 2 "bare leaf symlink token with a trailing slash -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md/")"
expect 2 "leaf symlink token with a doubled trailing slash -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/alias.md//")"
expect 2 "bare leaf symlink token with a doubled trailing slash -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md//")"
expect 2 "bare leaf symlink token with more trailing slashes than the strip cap -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md//////////////")"
expect 2 "bare leaf symlink token with a long /./ run -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md/./././././.")"
expect 2 "leaf symlink token with /. then more slashes than the strip cap -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/alias.md/.////////")"
expect 2 "bare leaf symlink token with a trailing /./ -> denied" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise alias.md/./")"
expect 2 "leaf symlink token with a trailing /. -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/alias.md/.")"
expect 0 "plain file token with a doubled trailing slash -> allowed" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise plain.md//")"
expect 0 "bare token naming a plain file in the cwd -> allowed" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise plain.md")"
expect 0 "bare token naming a benign leaf symlink -> allowed" \
    "$(payload "$TOOL" "$HIMMEL/public" "summarise benign-link.md")"
expect 0 "payload names a leaf symlink to a benign file outside every root -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/benign-link.md")"
expect 0 "payload names a plain file outside every root -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/plain.md")"
ln -s "$PHI_ROOT/.." "$HIMMEL/public/up-link"
expect 0 "payload names a symlink to the PARENT of a phi-roots root -> allowed" \
    "$(payload "$TOOL" "$HIMMEL" "summarise public/up-link")"
EGRESS_HOOK_BUDGET_S=0 expect 2 "budget overrun with no path token to trip the per-token check -> denied" \
    "$(payload "$TOOL" "$HIMMEL" "restyle the landing page")"
_probe() { probed="$probed|$1"; return 1; }
eval "$(sed -n '/^_salus_marked() {/,/^}/p' "$SCRIPT" | sed 's/\[ -e \("[^"]*"\) \]/_probe \1/')"
probed=""
_salus_marked "$HIMMEL/src/app" || true
case "$probed" in
    *"|/.salus"*) pass=$((pass + 1)) ;;
    *) fail=$((fail + 1)); echo "FAIL: the .salus ancestor walk never probed /.salus (probed: $probed)" ;;
esac
rm -f "$HOME/.config/claude-glm/phi-roots"

expect 2 "directly-registered agent-native server, salus cwd -> denied" \
    "$(payload 'mcp__agent-native-dispatch__generate' "$SALUS" "hello")"
expect 2 "upper-case server name, salus cwd -> denied" \
    "$(payload 'mcp__Agent-Native__x' "$SALUS" "hello")"
expect 0 "other MCP tool in a salus cwd -> not this hook's business" \
    "$(payload 'mcp__plugin_context7_context7__query-docs' "$SALUS" "hello")"
expect 0 "Bash tool in a salus cwd -> not this hook's business" \
    "$(jq -cn --arg c "$SALUS" '{cwd:$c,tool_name:"Bash",tool_input:{command:"ls"}}')"

expect 2 "malformed JSON naming agent-native -> denied" \
    '{"tool_name":"mcp__agent-native-dispatch__x", oops'
expect 0 "malformed JSON not naming agent-native -> allowed" \
    '{"tool_name":"Bash", oops'
out_rc=0
( cd "$SALUS" && jq -cn --arg t "$TOOL" '{tool_name:$t,tool_input:{prompt:"x"}}' | bash "$SCRIPT" >/dev/null 2>&1 ) || out_rc=$?
if [ "$out_rc" = 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: no-cwd payload from a salus pwd (want rc=2, got rc=$out_rc)"; fi

matcher=$(jq -r '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("block-agent-native-egress.sh"))) | .matcher] | join("|")' "$HOOKS_JSON" 2>/dev/null)
if [ -n "$matcher" ] && printf '%s\n' "$TOOL" | grep -Eq "^(${matcher})$" \
    && ! printf '%s\n' 'mcp__plugin_context7_context7__query-docs' | grep -Eq "^(${matcher})$"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL: hooks.json does not route $TOOL to block-agent-native-egress.sh (matcher='$matcher')"
fi
for name in 'mcp__Agent-Native__x' 'mcp__plugin_builder-visual_AGENT_NATIVE-dispatch__y' 'mcp__agent_Native__z' \
    'Bash'; do
    if [ -n "$matcher" ] && printf '%s\n' "$name" | grep -Eq "^(${matcher})$"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL: hooks.json matcher does not route mixed-case $name (matcher='$matcher')"
    fi
done

echo "test-block-agent-native-egress: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
