#!/usr/bin/env bash
# test-himmel-guard.sh — installs ONLY himmel-guard into an empty HOME (no himmel
# clone on the path) and proves the destructive-command guard denies from the
# installed copy. The suite is the spec.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MARKET="$(cd "$HERE/../.." && pwd)"
fail=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fail=1; }
want() { if [ "$2" = "$1" ]; then ok "$3"; else bad "$3 (rc $2)"; fi; }

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required"; exit 1; }

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

REPO="$(cd "$MARKET/.." && pwd)"
GUARD="$HERE"
OPS="$MARKET/plugins/himmel-ops"

code_of() { grep -vE '^[[:space:]]*(#|$)' "$1" | sed 's/ # swallow-ok:.*$//'; }
for pair in \
    scripts/hooks/block-docker-privesc.sh:fences/hooks/block-docker-privesc.sh \
    scripts/hooks/block-infra-destroy.sh:fences/hooks/block-infra-destroy.sh \
    scripts/hooks/infra-destroy-verbs.json:fences/hooks/infra-destroy-verbs.json \
    marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh:fences/hooks/block-token-shaped-web-query.sh \
    scripts/hooks/lib/hook-jq.sh:fences/hooks/lib/hook-jq.sh \
    scripts/hooks/lib/hook-jq.sh:lib/hook-jq.sh \
    scripts/hooks/lib/guard-unwrap.sh:fences/hooks/lib/guard-unwrap.sh \
    scripts/hooks/lib/shell-tokenize.sh:fences/hooks/lib/shell-tokenize.sh \
    scripts/hooks/lib/shell-tokenize.sh:lib/shell-tokenize.sh \
    scripts/lib/bash-ast.sh:fences/lib/bash-ast.sh \
    scripts/lib/timeout-bin.sh:fences/lib/timeout-bin.sh \
    scripts/lib/himmel-scope.sh:lib/himmel-scope.sh; do
    edit=
    [ "${pair%%:*}" != scripts/hooks/block-docker-privesc.sh ] || edit='s/^set -euo pipefail$/set -uo pipefail/'
    if [ -s "$GUARD/hooks/${pair#*:}" ] && cmp -s <(code_of "$REPO/${pair%%:*}" | sed "$edit") <(code_of "$GUARD/hooks/${pair#*:}"); then ok "same code: ${pair#*:}"; else bad "copy drifted from ${pair%%:*}"; fi
done

cat > "$tmp/lang-probe.sh" <<'PROBE'
{ printenv LANG || echo unset; } >"$LANG_SEEN"
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$tmp/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} LANG_SEEN="$tmp/lang-seen" \
        bash "$GUARD/hooks/translate-tool-call.sh" "$tmp/lang-probe.sh" >/dev/null 2>&1 </dev/null
    lang_seen="$lang_seen$(cat "$tmp/lang-seen")|"
done
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then ok "14008 every check starts with a language"; else bad "14008 every check starts with a language: want 'C|en_US.UTF-8|unset|', got '$lang_seen'"; fi

cat > "$tmp/all-probe.sh" <<'PROBE'
echo "${LC_ALL-unset} ${LANG-unset}" >"$LANG_SEEN"
PROBE
cp "$tmp/all-probe.sh" "$tmp/block-token-shaped-web-query.sh"
own_wants='unset C|unset en_US.UTF-8|C.UTF-8 unset|' host_wants='unset C|unset en_US.UTF-8|C.UTF-8 unset|' utf8=C.UTF-8
if [ "$(uname -s)" = Darwin ]; then host_wants='C C|C en_US.UTF-8|C unset|' utf8=en_US.UTF-8; fi
for row in 'not a call|{}' 'a call it translates|{"tool_name":"run_terminal_command","tool_input":{"command":"ls"}}' 'a call as it is|{"tool_name":"Read","tool_input":{}}'; do
    for system in darwin24 linux-gnu; do
        for probe in "$tmp/all-probe.sh" "$tmp/block-token-shaped-web-query.sh" block-token-shaped-web-query.sh; do
            all_seen='' want=$host_wants
            [ "$probe" = "$tmp/all-probe.sh" ] || want=$own_wants
            for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
                : > "$tmp/all-seen"
                printf '%s' "${row#*|}" | (cd "$tmp" && env -u LC_ALL -u LANG -u LC_CTYPE OSTYPE="$system" ${lang_set:+"$lang_set"} LANG_SEEN="$tmp/all-seen" \
                    bash "$GUARD/hooks/translate-tool-call.sh" "$probe") >/dev/null 2>&1
                all_seen="$all_seen$(cat "$tmp/all-seen")|"
            done
            label="14306 ${row%%|*}, ${probe#"$tmp/"}$([ "${probe#/}" = "$probe" ] || echo ' by its path'), with OSTYPE=$system"
            if [ "$all_seen" = "$want" ]; then ok "$label: the check's language"; else bad "$label: want '$want', got '$all_seen'"; fi
        done
    done
done

mkdir -p "$tmp/web-project/scripts/hooks"
printf '%s\n' "tok_re='sample-[[:alnum:]]{4}'" > "$tmp/web-project/scripts/hooks/detect-token-in-output.sh"
web_rc() {
    local rc=0
    jq -nc --arg q "$1" '{hook_event_name:"PreToolUse",tool_name:"WebSearch",tool_input:{query:$q}}' | env -u LC_ALL -u LANG -u LC_CTYPE -u WEB_TOKEN_QUERY_OK ${2:+"$2"} CLAUDE_PROJECT_DIR="$tmp/web-project" \
        bash "$GUARD/hooks/translate-tool-call.sh" "$GUARD/hooks/fences/hooks/block-token-shaped-web-query.sh" >/dev/null 2>"$tmp/web.err" || rc=$?
    [ "$rc" != 2 ] || grep -qF 'holds a GitHub-token-shaped string' "$tmp/web.err" || rc="2 for another reason: $(cat "$tmp/web.err")"
    echo "$rc"
}
want 2 "$(web_rc 'what is sample-äöüé' "LANG=$utf8")" "14306 web search, LANG=$utf8: a project's own pattern still reads letters outside English"
want 2 "$(web_rc 'what is sample-äöüé' "LC_ALL=$utf8")" "14306 web search, LC_ALL=$utf8: a project's own pattern still reads letters outside English"
want 2 "$(web_rc 'what is sample-abcd' '')" "14306 web search, no language set: the check still refuses"
want 0 "$(web_rc 'wie wird das Wetter in Köln' '')" "14306 web search, no language set: an ordinary search passes"

cat > "$tmp/dg-lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
dg_lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$tmp/dg-lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$tmp/dg-lang-probe.sh" LANG_SEEN="$tmp/dg-lang-seen" DESTRUCTIVE_OK=1 \
        bash "$GUARD/hooks/block-destructive-commands.sh" >/dev/null 2>&1 </dev/null || :
    dg_lang_seen="$dg_lang_seen$(cat "$tmp/dg-lang-seen")|"
done
if [ "$dg_lang_seen" = 'C|en_US.UTF-8|unset|' ]; then ok "14303 himmel-guard block-destructive-commands starts with a language"; else bad "14303 himmel-guard block-destructive-commands starts with a language: want 'C|en_US.UTF-8|unset|', got '$dg_lang_seen'"; fi

dg="$GUARD/hooks/block-destructive-commands.sh"
dg_rc() {
    local c=$1 rc=0
    shift
    jq -nc --arg c "$c" '{tool_name:"Bash",tool_input:{command:$c}}' | env ${1+"$@"} bash "$dg" >/dev/null 2>"$tmp/dg.err" || rc=$?
    echo "$rc"
}
long="echo$(printf ' a%.0s' {1..4000})"
for l in LC_ALL= LC_ALL=C LC_ALL=C.UTF-8; do
    for c in \
        'rm -rf /tmp/x' 'rm --recursive /tmp/x' "rm -\$f /tmp/x" $'rm \\\n-rf /tmp/x' 'find /tmp/x -exec rm -rf {} ;' \
        'find /tmp/x -delete' 'find /tmp/x -exec rm {} ;' 'ls | xargs rm' \
        'fd -x rm' 'fd --exec-batch rm' 'find /tmp/x -execdir sudo rm {} +' 'find /tmp/x -okdir rm {} ;' 'ls | xargs -n 1 rm' \
        $'ls\nfind /tmp/x -exec rm {} ;' $'ls |\nxargs rm' $'ls\r\nfind /tmp/x -delete' $'find /tmp/x\r -delete' \
        'find /tmp/ümläut -exec rm {} ;' "$long; ls | xargs rm" "$long; find /tmp/x -delete"; do
        want 2 "$(dg_rc "$c" "$l")" "13189 deny $l: ${c:0:60}"
    done
    for c in \
        '' "$long" 'echo ümläut' 'find /tmp/x -exec ls {} ;' 'ls | xargs grep rm' \
        $'find /tmp/x\n-exec rm {} ;' $'find /tmp/x -exec\r\nrm {} ;' $'xargs\nrm'; do
        want 0 "$(dg_rc "$c" "$l")" "13189 allow $l: ${c:0:60}"
    done
done
rc=0
printf '{"tool_name":"Bash","tool_input":{"command":"find /tmp/\377 -exec rm {} ;"}}' | bash "$dg" >/dev/null 2>&1 || rc=$?
want 2 "$rc" "13189 deny: a byte that is not valid UTF-8"
mkdir "$tmp/fake"
real_grep=$(command -v grep)
cat > "$tmp/fake/grep" <<EOF
#!/bin/sh
[ "\$1 \$2" = "-E -e" ] && exit 2
exec "$real_grep" "\$@"
EOF
chmod +x "$tmp/fake/grep"
for c in 'ls | xargs rm' 'find /tmp/x -exec ls rm' 'find /tmp/x -delete'; do
    want 2 "$(dg_rc "$c" PATH="$tmp/fake:$PATH")" "13189 a failing grep refuses: $c"
    if grep -qF 'grep ended with code 2' "$tmp/dg.err"; then ok "13189 the refusal names grep and its code: $c"; else bad "13189 the refusal names grep and its code: $c"; fi
done
for c in 'ls -la /tmp/x' 'rm /tmp/x/file' 'git status'; do
    want 0 "$(dg_rc "$c" PATH="$tmp/fake:$PATH")" "13189 an ordinary command starts no search program: $c"
done
cat > "$tmp/fake/grep" <<EOF
#!/bin/sh
case " \${GREP_OPTIONS-} " in *" -v "*) [ "\$1 \$2" = "-E -e" ] && exit 1 ;; esac
exec "$real_grep" "\$@"
EOF
for c in 'ls | xargs rm' 'find /tmp/x -exec rm {} ;' 'find /tmp/x -delete'; do
    want 2 "$(dg_rc "$c" PATH="$tmp/fake:$PATH" GREP_OPTIONS=-v)" "13189 GREP_OPTIONS=-v still refuses: $c"
done
mkdir "$tmp/noexec"
for t in bash jq tr dirname git; do ln -s "$(command -v "$t")" "$tmp/noexec/$t"; done
printf '#!/bin/sh\n' > "$tmp/noexec/grep"
for c in 'ls | xargs rm' 'find /tmp/x -exec rm {} ;' 'find /tmp/x -delete'; do
    rc=$(dg_rc "$c" PATH="$tmp/noexec")
    grep -qF 'grep ended with code 126' "$tmp/dg.err" || rc="$rc for another reason"
    want 2 "$rc" "13189 a grep file without the execute bit refuses: $c"
done
want 0 "$(dg_rc 'git status' PATH="$tmp/noexec")" "13189 the same folder, an ordinary command"
rc=0
jq -nc '{tool_name:"Bash",tool_input:{command:"ls | xargs rm"}}' | bash -c 'printf() { [ "${FUNCNAME[1]-}" != _ere ] || return 1; builtin printf "$@"; }; export -f printf; exec bash "$1"' _ "$dg" >/dev/null 2>"$tmp/dg.err" || rc=$?
grep -qF 'broke off with code 1)' "$tmp/dg.err" || rc="$rc for another reason"
want 2 "$rc" "13189 a text for grep that breaks off refuses"
rc=0
jq -nc '{tool_name:"Bash",tool_input:{command:"ls | xargs rm"}}' | bash -c 'grep() { return 1; }; export -f grep; exec bash "$1"' _ "$dg" >/dev/null 2>&1 || rc=$?
want 2 "$rc" "13189 an inherited grep function does not answer for the search"
rc=0
printf 'readonly GREP_OPTIONS=x\n' > "$tmp/ro-env"
jq -nc '{tool_name:"Bash",tool_input:{command:"ls | xargs rm"}}' | env BASH_ENV="$tmp/ro-env" bash "$dg" >/dev/null 2>"$tmp/dg.err" || rc=$?
grep -qF 'cannot be cleared' "$tmp/dg.err" || rc="$rc for another reason"
want 2 "$rc" "13189 a GREP_OPTIONS that cannot be cleared refuses"

mkdir -p "$tmp/jq-home" "$tmp/jq-project/.claude"
translate() {
    local rc=0 payload=$1
    shift
    printf '%s' "$payload" | env -u CLAUDE_CONFIG_DIR -u HANDOVER_DIR -u HIMMEL_WORKER HOME="$tmp/jq-home" CLAUDE_PROJECT_DIR="$tmp/jq-project" \
        bash "$GUARD/hooks/translate-tool-call.sh" "$@" >/dev/null 2>"$tmp/dg.err" || rc=$?
    if grep -qF 'could not answer' "$tmp/dg.err"; then rc="$rc for another reason"; fi
    echo "$rc"
}
foreign_rm='{"hook_event_name":"preToolUse","tool_name":"Shell","tool_input":{"command":"rm -rf /tmp/x"}}'
privileged='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"docker run --privileged alpine true"}}'
docker_guard="$GUARD/hooks/fences/hooks/block-docker-privesc.sh"
jq -n '{hooks:{PreToolUse:[{matcher:"Write",hooks:[{type:"command",command:"bash block-docker-privesc.sh"}]}]}}' > "$tmp/jq-project/.claude/settings.json"
# shellcheck disable=SC2016 # jq text, not shell
printf '%s\n' 'def has($k): false;' > "$tmp/jq-home/.jq"
want 2 "$(dg_rc 'rm -rf /tmp/x' HOME="$tmp/jq-home")" "12116 a jq library in the home folder that redefines has: rm -rf is still refused"
printf '%s\n' 'def length: 0;' > "$tmp/jq-home/.jq"
want 2 "$(translate "$foreign_rm" "$dg")" "12116 a jq library in the home folder that redefines length: another harness's rm -rf is still translated and refused"
# shellcheck disable=SC2016 # jq text, not shell
printf '%s\n' 'def test($r): true;' > "$tmp/jq-home/.jq"
want 2 "$(translate "$privileged" --himmel-skip "$docker_guard")" "12116 a jq library in the home folder that redefines test: a project hook for Write does not switch the docker check off for Bash"
want 0 "$(translate "$privileged" --himmel-skip "$GUARD/hooks/fences/hooks/block-busy-loop.sh")" "14727 an older hook list that still names the deleted block-busy-loop goes on"
want "2 for another reason" "$(translate "$privileged" --himmel-skip "$GUARD/hooks/fences/hooks/no-such-check.sh")" "14727 any other missing check still refuses"
fence_rc() {
    local rc=0
    printf '%s' "$2" | env HOME="$tmp/jq-home" bash "$GUARD/hooks/fences/hooks/$1.sh" >/dev/null 2>&1 || rc=$?
    echo "$rc"
}
printf '%s\n' 'def join(s): "x";' > "$tmp/jq-home/.jq"
want 2 "$(fence_rc block-infra-destroy '{"tool_name":"Bash","tool_input":{"command":"terraform destroy"}}')" "12116 a jq library in the home folder that redefines join: terraform destroy is still refused"
printf '%s\n' 'def broken' > "$tmp/jq-home/.jq"
want 2 "$(fence_rc block-docker-privesc "$privileged")" "12116 a jq library in the home folder that does not parse: docker run --privileged is still refused"
hidden=$(printf '{"tool_name":"WebSearch","tool_input":{"query":"\\u0067hp_%s"}}' "$(printf 'a%.0s' {1..36})")
want 2 "$(fence_rc block-token-shaped-web-query "$hidden")" "12116 a jq library in the home folder that does not parse: a web query with an escaped token shape is still refused"

if cmp -s <(code_of "$REPO/scripts/hooks/lib/guard-unwrap.sh") <(code_of "$GUARD/hooks/lib/guard-unwrap.sh" | grep -v 'export LC_'); then ok "same code: lib/guard-unwrap.sh"; else bad "lib/guard-unwrap.sh drifted from scripts/hooks/lib/guard-unwrap.sh"; fi

like="$tmp/himmel-like"
foreign="$tmp/foreign"
mkdir -p "$like/.claude" "$like/scripts" "$foreign" "$tmp/profile-home"
cp -R "$REPO/scripts/hooks" "$REPO/scripts/lib" "$REPO/scripts/guardrails" "$like/scripts/"
jq -n '{enabledPlugins:{"himmel-ops@himmel":true},hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-destructive-commands.sh\""}]}]}}' > "$like/.claude/settings.json"
{ git init -q "$like" && git init -q "$foreign"; } || bad "fixture git init"

registry="$tmp/profile-home/.claude/plugins/installed_plugins.json"
mkdir -p "${registry%/*}" && jq -n '{plugins:{"himmel-ops@himmel":[{scope:"user"}]}}' > "$registry"

runs() {
    local project=$1 tool=$2 payload=$3 fence=$4 n=0 spec file root cmd rc
    shift 4
    for spec in "$@"; do
        file=${spec%%:*} root=${spec#*:}
        while IFS= read -r cmd; do
            [ -n "$cmd" ] || continue
            rc=0
            printf '%s' "$payload" | (cd "${from:-$project}" && env -u HANDOVER_DIR -u HIMMEL_WORKER -u CLAUDE_CONFIG_DIR \
                HOME="$tmp/profile-home" HIMMEL_REPO="$like" CLAUDE_PROJECT_DIR="$project" CLAUDE_PLUGIN_ROOT="$root" \
                sh -c "$cmd") >/dev/null 2>&1 || rc=$?
            [ "$rc" = 2 ] && n=$((n + 1))
        done < <(jq -r --arg t "$tool" --arg f "$fence.sh" \
            '.hooks.PreToolUse[]? | select(.matcher as $m | $m == "*" or ($t | test("^(" + $m + ")$"))) | .hooks[].command | select(contains($f))' "$file")
    done
    echo "$n"
}

bash_payload() { jq -nc --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
token="ghp_$(printf 'a1%.0s' {1..18})"
FENCES="block-destructive-commands block-docker-privesc block-infra-destroy block-token-shaped-web-query"
payload_for() {
    case "$1" in
        block-destructive-commands) bash_payload "rm -rf /tmp/himmel-guard-fixture" ;;
        block-docker-privesc) bash_payload "docker run --privileged alpine true" ;;
        block-infra-destroy) bash_payload "terraform destroy" ;;
        block-token-shaped-web-query) jq -nc --arg q "$token" '{hook_event_name:"PreToolUse",tool_name:"WebSearch",tool_input:{query:$q}}' ;;
    esac
}
tool_for() { case "$1" in block-token-shaped-web-query) echo WebSearch ;; *) echo Bash ;; esac; }

guard_spec="$GUARD/hooks/hooks.json:$GUARD"
ops_spec="$OPS/hooks/hooks.json:$OPS"
like_spec="$like/.claude/settings.json:$like"
for f in $FENCES; do
    p=$(payload_for "$f") t=$(tool_for "$f")
    want 1 "$(runs "$foreign" "$t" "$p" "$f" "$guard_spec")" "G1 guard only, foreign repo: $f denies"
    want 1 "$(runs "$like" "$t" "$p" "$f" "$like_spec" "$guard_spec" "$ops_spec")" "G2 guard + ops, himmel repo: $f runs exactly once"
    want 1 "$(runs "$like" "$t" "$p" "$f" "$like_spec" "$ops_spec")" "G3 ops only, himmel repo: $f runs"
    want 0 "$(runs "$foreign" "$t" "$p" "$f" "$ops_spec")" "G3 ops only, foreign repo: $f does not run"
    benign=$(bash_payload "docker ps; terraform plan; ls")
    [ "$t" = Bash ] || benign='{"hook_event_name":"PreToolUse","tool_name":"WebSearch","tool_input":{"query":"himmel"}}'
    want 0 "$(runs "$foreign" "$t" "$benign" "$f" "$guard_spec")" "G1 guard only, foreign repo: $f lets a benign call through"
done

adopted="$tmp/adopted"
mkdir -p "$adopted/.claude" && git init -q "$adopted"
jq -n '{enabledPlugins:{"himmel-ops@himmel":true},hooks:{Stop:[{hooks:[{type:"command",command:"node run-hook-with-bash.js x.sh"}]}]}}' > "$adopted/.claude/settings.json"
for f in block-docker-privesc block-infra-destroy; do
    want 1 "$(runs "$adopted" Bash "$(payload_for "$f")" "$f" "$guard_spec" "$ops_spec")" "adopted repo without a project copy: $f still runs once"
done

jq -n '{hooks:{Stop:[{hooks:[{type:"command",command:"node run-hook-with-bash.js x.sh"}]}]},permissions:{allow:["Bash(bash block-docker-privesc.sh)"]}}' > "$adopted/.claude/settings.json"
for f in block-docker-privesc block-token-shaped-web-query; do
    want 1 "$(runs "$adopted" "$(tool_for "$f")" "$(payload_for "$f")" "$f" "$guard_spec")" "adopted repo without himmel-ops enabled, hook name only in permissions: guard still runs $f"
done

jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"bash block-docker-privesc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 1 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "11625 a project hook whose script is gone: guard still runs"
mkdir -p "$adopted/scripts/hooks" "$adopted/scripts/lib"
for f in block-destructive-commands block-docker-privesc block-infra-destroy; do : > "$adopted/$f.sh"; : > "$adopted/scripts/hooks/$f.sh"; done
: > "$adopted/scripts/hooks/run-hook-with-bash.js"; : > "$adopted/scripts/lib/run-node.sh"
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash block-docker-priv\u0065sc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 0 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "an escaped guard name in a project hook still prevents a duplicate"
jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",if:"Bash(git *)",command:"bash block-docker-privesc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 1 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "project hook narrowed by if: guard still runs"
d=block-destructive-commands
jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"bash block-destructive-commands.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 0 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "project hook for Bash: $d stands down on Bash"

wide="$tmp/wide" wide_user="$tmp/profile-home/.claude/settings.json"
mkdir -p "$wide/.claude" && git init -q "$wide"
wire="$REPO/scripts/lib/wire-pretooluse-hooks.sh"
for form in wrapped plain; do for place in "$wide/.claude/settings.local.json" "$wide_user"; do
    if [ "$form" = plain ]; then HIMMEL_PROVENANCE_DIR="$tmp/prov" bash "$wire" "$place" "$like" >/dev/null; else bash "$wire" --print-trio "$like" | jq '{hooks: {PreToolUse: map(.stanza)}}' > "$place"; fi || bad "fixture $form install into ${place##*/}"
    own_start=1
    [ "$form" = plain ] || own_start=0
    want 1 "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$place:$like" "$guard_spec")" "14929 $form install in ${place##*/}: $d runs once beside the plugin"
    want 0 "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 $form install in ${place##*/}: the plugin is the one that steps aside"
    mv "$like/scripts/hooks/$d.sh" "$tmp/$d.kept"
    want 1 "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 $form install in ${place##*/}, its script is gone: the plugin runs $d"
    mv "$tmp/$d.kept" "$like/scripts/hooks/$d.sh"
    jq -n '{permissions:{allow:["Bash(bash block-destructive-commands.sh)"]}}' > "$wide/.claude/settings.json"
    want "$own_start" "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$place:$like")" "14929 $form install in ${place##*/}, the project only names $d: a wrapped start steps aside, a plain one does not"
    want 1 "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$place:$like" "$guard_spec")" "14929 $form install in ${place##*/}, the project only names $d: $d still runs once"
    rm "$wide/.claude/settings.json" "$place"
done; done
: > "$tmp/node" && chmod 644 "$tmp/node"
for program in /bin/true node "$tmp/node" "$tmp/node
/bin/bash"; do
    bash "$wire" --print-trio "$like" --node "$program" | jq '{hooks: {PreToolUse: map(.stanza)}}' > "$wide_user"
    want 1 "$(runs "$wide" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 a wrapped install whose program is no node that can start ($(printf '%q' "${program##*/}")): the plugin runs $d"
done
rm "$wide_user"
hook_for() { jq -n --arg c "$1" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]}]}}' > "${2:-$adopted}/.claude/settings.json"; }
own_says() {
    local cmd
    cmd=$(jq -r --arg t "$1" --arg f "$3.sh" '.hooks.PreToolUse[] | select(.matcher == $t) | .hooks[].command | select(contains($f))' "$own/.claude/settings.json")
    printf '%s' "$2" | (cd "$own" && env -u HANDOVER_DIR -u HIMMEL_WORKER -u CLAUDE_CONFIG_DIR HOME="$tmp/profile-home" CLAUDE_PROJECT_DIR="$own" sh -c "$cmd") >"$tmp/own.out" 2>&1
    if [ "$?" = 2 ] && grep -qF "$3: " "$tmp/own.out"; then ok "$4"; else bad "$4: $(head -c 300 "$tmp/own.out")"; fi
}
own="$tmp/own"
mkdir -p "$own/.claude" && git init -q "$own" && cp -R "$like/scripts" "$own/" && cp -R "$REPO/scripts/himmel" "$REPO/scripts/harnesses" "$own/scripts/"
for f in block-destructive-commands block-docker-privesc block-infra-destroy; do
    p=$(payload_for "$f") at="\"\$CLAUDE_PROJECT_DIR/scripts/hooks"
    launch="node $at/run-hook-with-bash.js\""
    chain="$launch --chain --entry-timeout-s=180 $at/block-read-secrets.sh\" $at/$f.sh\" $at/auto-approve-safe-bash.sh\""
    for c in "echo $f.sh" "ls $at/$f.sh\"" "true # bash $f.sh" "grep -c x $at/$f.sh\" || true" "bash -n $at/$f.sh\"" \
        "bash $at/other.sh\" $at/$f.sh\"" "bash $at/$f.sh\" || true" "bash $at/$f.sh\"; exit 0" "echo bash $f.sh" \
        "bash $at/not-$f.sh\"" "bash not-$f.sh" "bash $at/$f.sh.off\"" "bash \"\$(echo x)\" $f.sh" \
        "$launch $at/other.sh\" $at/$f.sh\"" "echo $chain" "$chain || true" "$chain; exit 0" \
        "$launch --chain --lifecycle $at/$f.sh\"" "$at/$f.sh\"" "sh $at/$f.sh\""; do
        hook_for "$c"
        want 1 "$(runs "$adopted" Bash "$p" "$f" "$guard_spec")" "11625 a project hook that only names $f: $c"
    done
    for c in "bash $at/$f.sh\"" "bash scripts/hooks/$f.sh" "command -p bash $at/$f.sh\"" "$launch $at/$f.sh\"" "$chain" \
        "if [ -f $at/../lib/run-node.sh\" ]; then command -p sh $at/../lib/run-node.sh\" ${chain#node }; else $chain; fi"; do
        hook_for "$c" "$own"
        own_says Bash "$p" "$f" "11625 a project hook that starts $f refuses by itself: $c"
        want 0 "$(runs "$own" Bash "$p" "$f" "$guard_spec")" "11625 a project hook that starts $f: $c"
    done
done
installed=$(bash "$REPO/scripts/lib/wire-pretooluse-hooks.sh" --print-chain "\$CLAUDE_PROJECT_DIR" | jq -r --arg n "$d" '.[] | select(.name == $n) | .cmd')
hook_for "$installed" "$own"
own_says Bash "$(payload_for "$d")" "$d" "14929 the hook that the install writes refuses by itself"
want 0 "$(runs "$own" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 the hook that the install writes: the plugin does not run $d a second time"
for c in "${installed/; then bash/; then echo}" "${installed/; else echo/ || true; else echo}" "$installed; exit 0" "${installed//project-check/own-check}" "${installed/exit 2; fi/exit 0; fi}" "${installed/so the call was refused/so the call was refused \${gone?\}}"; do
    hook_for "$c" "$own"
    want 1 "$(runs "$own" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 the install's hook with a changed start or ending: the guard still runs: ${c:0:70}"
done
hook_for "${installed//scripts/gone}"
want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14929 the install's hook whose script is gone: the guard still runs"
jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",async:true,command:"bash block-docker-privesc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 1 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "11625 a project hook that runs beside the call cannot refuse it: guard still runs"
cp "$REPO/.claude/settings.json" "$own/.claude/settings.json"
own_bash=$(jq -r --arg f "$d.sh" '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains($f))' "$own/.claude/settings.json")
for c in "true # $own_bash" "echo ${own_bash#*; }" "${own_bash%; exit 2}; exit 0" \
    "${own_bash/exec /: }" "${own_bash/command -p sh -c \'b=*\$@\"\'/command -p sh -c \'exit 0\'}" \
    "${own_bash/command -p sh -c \'b=*\$@\"\'/command -p sh -c \'BODY\'}"; do
    hook_for "$c"
    want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 himmel's own hook, but not started or its answer thrown away: ${c:0:20} ... ${c: -20}"
done
p=$(payload_for "$d")
want 1 "$(runs "$own" Bash "$p" "$d" "$own/.claude/settings.json:$own")" "11625 himmel's own project hooks refuse once"
own_says Bash "$p" "$d" "11625 and it is $d that refuses"
want 0 "$(runs "$own" Bash "$p" "$d" "$guard_spec")" "11625 and the plugin does not run $d a second time"
earlier_bash=$(jq -rn --arg c "$own_bash" '$c | sub("127[)] echo \"himmel: this call is refused[.].*?;; "; "")')
if [ "$earlier_bash" != "$own_bash" ]; then ok "14666 the earlier ending differs from today's"; else bad "14666 the earlier ending is not another text"; fi
hook_for "$earlier_bash" "$own"
want 0 "$(runs "$own" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14666 a project hook with the earlier ending: the plugin does not run $d a second time"
hook_for "$(jq -rn --arg c "$own_bash" '$c | sub("127[)] echo \"himmel: this call is refused[.].*?;; "; "127) exit 0 ;; ")')" "$own"
want 1 "$(runs "$own" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14666 a project hook that lets a call through when no bash is found: the guard still runs"
# shellcheck disable=SC2016 # jq text, not shell
for said in '${gone?}' '$(exit 1)' '`exit 1`' '$cause'; do
    for place in 'is missing, so this call' 'this call is refused[.]' 'the hook entry ended'; do
        hook_for "$(jq -rn --arg c "$own_bash" --arg p "$place" --arg s "$said" '$c | sub($p; $s)')" "$own"
        want 1 "$(runs "$own" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "14666 a project hook whose message holds $said instead of '$place': the guard still runs"
    done
done
hook_for "node \"\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" --chain \"\$CLAUDE_PROJECT_DIR/gone/$d.sh\""
want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 a chain whose script is gone: guard still runs"
hook_for "node \"\$CLAUDE_PROJECT_DIR/gone/run-hook-with-bash.js\" --chain \"\$CLAUDE_PROJECT_DIR/scripts/hooks/$d.sh\""
want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 a chain whose launcher is gone: guard still runs"
mkdir "$adopted/hooks" && : > "$adopted/hooks/$d.sh"
hook_for "bash \"\$CLAUDE_PROJECT_DIR/team hooks/$d.sh\""
want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 a script that is gone from a folder with a space, its namesake is there: guard still runs"
hook_for "bash scripts/hooks/$d.sh"
want 1 "$(from=$tmp runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 a relative path, started from another folder: guard still runs"
mkdir "$tmp/nonode"
for f in bash sh env jq git cat sed grep awk tr head tail cut sort uniq wc dirname basename mktemp rm mkdir date uname ps sleep; do ln -s "$(command -v "$f")" "$tmp/nonode/$f"; done
hook_for "node \"\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" \"\$CLAUDE_PROJECT_DIR/scripts/hooks/$d.sh\""
want 1 "$(PATH=$tmp/nonode runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 the launcher without Node on the machine: guard still runs"
node_form=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$adopted/.claude/settings.json")
hook_for "if [ -f \"\$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh\" ]; then $node_form; else $node_form; fi"
want 1 "$(PATH=$tmp/nonode runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 plain node in both branches, without Node: guard still runs"
hook_for "$node_form"
ln -s "$(command -v node)" "$tmp/nonode/node"
want 0 "$(PATH=$tmp/nonode runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec")" "11625 the same with Node: the plugin steps aside"
rm -f "$adopted/scripts/hooks/"block-*.sh
hook_for "bash block-destructive-commands.sh"
cp -R "$GUARD" "$tmp/any-tool"
jq '.hooks.PreToolUse[0].matcher = "*"' "$GUARD/hooks/hooks.json" > "$tmp/any-tool/hooks/hooks.json"
printf '#!/usr/bin/env bash\nexit 2\n' > "$tmp/any-tool/hooks/$d.sh"
want 1 "$(runs "$adopted" mcp__any__run "$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"mcp__any__run",tool_input:{}}')" "$d" "$tmp/any-tool/hooks/hooks.json:$tmp/any-tool")" "project hook for Bash only: $d is still started for an mcp__ call"
jq -n '{enabledPlugins:{"himmel-ops@himmel":true},hooks:{Stop:[{hooks:[{type:"command",command:"node run-hook-with-bash.js x.sh"}]}]},permissions:{allow:["Bash(bash block-destructive-commands.sh)"]}}' > "$adopted/.claude/settings.json"
want 1 "$(runs "$adopted" Bash "$(payload_for "$d")" "$d" "$guard_spec" "$ops_spec")" "$d named only in permissions, himmel-ops active: guard still runs it"
cp "$registry" "$registry.user"
jq -n --arg p "$foreign" '{plugins:{"himmel-ops@himmel":[{scope:"project",projectPath:$p}]}}' > "$registry"
want 2 "$(runs "$like" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec" "$ops_spec")" "himmel-ops installed for another project: guard does not stand down"
cp "$registry.user" "$registry"
mv "$registry" "$registry.off"
want 2 "$(runs "$like" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec" "$ops_spec")" "himmel-ops enabled but not installed: guard does not stand down"
mv "$registry.off" "$registry"

cp -R "$GUARD" "$tmp/mutant"
sed 's/himmel | adopted)/no-such-scope)/' "$GUARD/hooks/translate-tool-call.sh" > "$tmp/mutant/hooks/translate-tool-call.sh"
if cmp -s "$GUARD/hooks/translate-tool-call.sh" "$tmp/mutant/hooks/translate-tool-call.sh"; then bad "mutant: nothing was mutated"; fi
for f in block-docker-privesc block-infra-destroy block-token-shaped-web-query; do
    want 2 "$(runs "$like" "$(tool_for "$f")" "$(payload_for "$f")" "$f" "$tmp/mutant/hooks/hooks.json:$tmp/mutant" "$ops_spec")" "mutant: without the skip $f runs twice"
done

sh_bin=$(command -v sh)
wrapper=hooks/translate-tool-call.sh
broken="$tmp/broken"
short="$tmp/short"
cp -R "$GUARD" "$broken"
cp -R "$GUARD" "$short"
sed 's/ limit=8 / limit=3 /' "$GUARD/$wrapper" > "$short/$wrapper"
want 1 "$(diff "$GUARD/$wrapper" "$short/$wrapper" | grep -c '^>')" "no answer: the short-limit copy differs from the wrapper in one line"
stand_in() {
    local f="$1/hooks/fences/hooks/$2.sh"
    [ "$2" != block-destructive-commands ] || f="$1/hooks/$2.sh"
    if [ "$3" = missing ]; then rm -f "$f"; else printf '#!/usr/bin/env bash\n%s\n' "$3" > "$f"; fi
}
call() {
    local cmd t0=$SECONDS
    cmd=$(jq -r --arg f "$2.sh" '.hooks.PreToolUse[].hooks[].command | select(contains($f))' "$1/hooks/hooks.json")
    call_rc=0
    printf '%s' "$3" | (cd "$proj" && env -u HANDOVER_DIR -u HIMMEL_WORKER -u CLAUDE_CONFIG_DIR HOME="$tmp/profile-home" HIMMEL_REPO="$like" CLAUDE_PROJECT_DIR="$proj" CLAUDE_PLUGIN_ROOT="$1" PATH="${4:-$PATH}" ${sec:+SECONDS="$sec"} "$sh_bin" -c "$cmd") > "$tmp/call.out" 2> "$tmp/call.err" || call_rc=$?
    call_secs=$((SECONDS - t0))
}
proj=$foreign
sec=
way_out='the user can turn the plugin off: type /plugin disable himmel-guard@himmel in Claude Code and then /reload-plugins, or run claude plugin disable himmel-guard@himmel in a terminal in the project'\''s folder and start Claude Code again.'
refused() {
    if [ "$call_rc" = 2 ] && grep -qF "himmel-guard: $1 could not answer ($2), so this call was not run." "$tmp/call.err" && grep -qF "$way_out" "$tmp/call.err"; then ok "$3"; else bad "$3 (rc $call_rc after ${call_secs}s: $(tail -n 2 "$tmp/call.err"))"; fi
}
gone() {
    local p alive pids
    [ -s "$1" ] || return 1
    case "$1" in "$tmp"/*) pids=$(< "$1") ;; *) return 1 ;; esac
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        alive=0
        for p in $pids; do ! kill -0 "$p" 2>/dev/null || alive=1; done
        [ "$alive" = 1 ] || return 0
        sleep 0.2
    done
    return 1
}
benign_for() {
    case "$1" in
        block-token-shaped-web-query) jq -nc '{hook_event_name:"PreToolUse",tool_name:"WebSearch",tool_input:{query:"himmel"}}' ;;
        *) bash_payload "ls" ;;
    esac
}
mark="$tmp/pids"
hang="sleep 40 & echo \"\$\$ \$!\" > '$mark'; wait"

for f in $FENCES; do
    p=$(benign_for "$f")
    stand_in "$broken" "$f" 'kill -s TERM $$'
    call "$broken" "$f" "$p"
    refused "$f" "it ended with code 143" "no answer: $f killed by signal 15 is refused"
    stand_in "$broken" "$f" 'exit 1'
    call "$broken" "$f" "$p"
    refused "$f" "it ended with code 1" "no answer: $f ending with 1 is refused"
    stand_in "$broken" "$f" 'exit 127'
    call "$broken" "$f" "$p"
    refused "$f" "it ended with code 127" "no answer: $f ending with 127 is refused"
    stand_in "$broken" "$f" missing
    call "$broken" "$f" "$p"
    refused "$f" "it ended with code 127" "no answer: $f with its file missing is refused"
    rm -f "$mark"
    stand_in "$short" "$f" "$hang"
    call "$short" "$f" "$p"
    refused "$f" "stopped after 3 seconds" "no answer: $f hanging is refused"
    if [ "$call_secs" -le 5 ] && gone "$mark"; then ok "no answer: $f hanging ends in the limit plus 2 s and leaves no process"; else bad "no answer: $f hanging took ${call_secs}s or left a process"; fi
    want block "$(jq -r --arg f "$f.sh" '.hooks.PreToolUse[].hooks[] | select(.command | contains($f)) | .onFailure // "unset"' "$GUARD/hooks/hooks.json")" "no answer: Claude Code is told to refuse when the $f hook fails"
done

f=block-docker-privesc
p=$(benign_for "$f")
rm -f "$mark"
stand_in "$broken" "$f" "$hang"
call "$broken" "$f" "$p"
refused "$f" "stopped after 8 seconds" "no answer: the real 8 s limit refuses a hanging check"
if [ "$call_secs" -ge 7 ] && [ "$call_secs" -le 10 ] && gone "$mark"; then ok "no answer: the real limit is 8 s and leaves no process"; else bad "no answer: the real limit took ${call_secs}s or left a process"; fi

sec=100
stand_in "$broken" "$f" 'exit 0'
call "$broken" "$f" "$p"
want 0 "$call_rc" "control: with SECONDS=100 in the environment an ordinary call passes"
sec=-100
rm -f "$mark"
stand_in "$broken" "$f" "$hang"
call "$broken" "$f" "$p"
refused "$f" "stopped after 8 seconds" "no answer: with SECONDS=-100 in the environment a hanging check is still refused"
if [ "$call_secs" -le 10 ] && gone "$mark"; then ok "no answer: with SECONDS=-100 the limit stays about 8 s"; else bad "no answer: with SECONDS=-100 it took ${call_secs}s or left a process"; fi
sec=

slow_jq() {
    mkdir -p "$tmp/slow$1"
    printf '#!/bin/sh\n/bin/sleep %s\nexec "%s" "$@"\n' "$1" "$(command -v jq)" > "$tmp/slow$1/jq"
    chmod +x "$tmp/slow$1/jq"
}
slow_jq 1
rm -f "$mark"
stand_in "$broken" "$f" "$hang"
call "$broken" "$f" "$p" "$tmp/slow1:$PATH"
refused "$f" "stopped after 8 seconds" "no answer: a slow jq and a hanging check are refused"
if [ "$call_secs" -lt 15 ] && { [ ! -s "$mark" ] || gone "$mark"; }; then ok "no answer: a slow jq and a hanging check end before 15 s"; else bad "no answer: a slow jq and a hanging check took ${call_secs}s or left a process"; fi
slow_jq 2
rm -f "$mark"
stand_in "$broken" "$f" "echo started > '$mark'; exit 0"
call "$broken" "$f" "$p" "$tmp/slow2:$PATH"
refused "$f" "stopped after 8 seconds" "no answer: with the 8 s used up before the check starts, the call is refused"
if [ ! -e "$mark" ]; then ok "no answer: with the 8 s used up, the check is not started"; else bad "no answer: with the 8 s used up, the check still started"; fi

naps="$tmp/naps"
mkdir -p "$tmp/spy"
{ printf '#!/bin/sh\nnaps="%s"\n' "$naps"; cat <<'SPY'
echo "$$ $PPID" >> "$naps"
exec /bin/sleep "$@"
SPY
} > "$tmp/spy/sleep"
chmod +x "$tmp/spy/sleep"
waits="n=0; while [ ! -s '$naps' ] && [ \$n -lt 50 ]; do /bin/sleep 0.1; n=\$((n + 1)); done; exit 0"
rm -f "$naps"
stand_in "$broken" "$f" "$waits"
call "$broken" "$f" "$p" "$tmp/spy:$PATH"
if [ "$call_rc" = 0 ] && gone "$naps"; then ok "no answer: right after an ordinary answer no process is left, the watcher's sleep included"; else bad "no answer: after an ordinary answer a process is left (rc $call_rc)"; fi

ours="$tmp/ours"
cp -R "$GUARD" "$ours"
proj=$like
for g in $FENCES; do
    rm -f "$naps" "$mark"
    stand_in "$ours" "$g" "echo started > '$mark'; exit 2"
    call "$ours" "$g" "$(payload_for "$g")" "$tmp/spy:$PATH"
    if [ "$call_rc" = 0 ] && [ ! -e "$mark" ] && [ ! -e "$naps" ]; then ok "control: in a himmel project $g ends 0 and starts no check"; else bad "control: in a himmel project $g ends $call_rc or starts a process"; fi
done
proj=$foreign

own() {
    call_rc=0
    call_secs=0
    printf '%s' "$2" | env -u CLAUDE_PROJECT_DIR HOME="$tmp/profile-home" PATH="${3:-$PATH}" "$(command -v bash)" "$1/$wrapper" "$1/hooks/fences/hooks/$f.sh" > "$tmp/call.out" 2> "$tmp/call.err" || call_rc=$?
}
nojq="$tmp/nojq"
mkdir -p "$nojq"
for c in bash sh cat grep dirname; do ln -s "$(command -v "$c")" "$nojq/$c"; done
call "$broken" "$f" "$p" "$nojq"
refused "$f" "jq is not installed. Install it, or turn the plugin off" "own refusal: without jq"
own "$GUARD" '{"hook_event_name":"PreToolUse","tool_name":"Shell","tool_input":"x"}'
refused "$f" "the tool call could not be translated, see jq's error above" "own refusal: a tool call that cannot be translated"
own "$GUARD" '{"hook_event_name":"PreToolUse","tool_name":"Bash","toolInputTruncated":true,"tool_input":{"command":"ls"}}'
refused "$f" "the harness cut the tool input short, so no check can judge all of it" "own refusal: a tool input cut short"
notable="$tmp/notable"
cp -R "$GUARD" "$notable"
rm -f "$notable/hooks/lib/harness-tool-map.json"
own "$notable" "$p"
refused "$f" "its tool table $(cd "$notable/hooks" && pwd)/lib/harness-tool-map.json is missing, unreadable or malformed" "own refusal: the tool table is missing"
call_rc=0
bash "$GUARD/$wrapper" < "$tmp/call.out" > /dev/null 2> "$tmp/call.err" || call_rc=$?
refused "a check (none was named)" "no check was named" "own refusal: no check named"
call_rc=0
bash "$GUARD/$wrapper" "$GUARD/hooks/fences/hooks/$f.sh" < "$tmp" > /dev/null 2> "$tmp/call.err" || call_rc=$?
refused "$f" "the hook payload could not be read" "own refusal: the payload cannot be read"

unchanged() {
    stand_in "$broken" "$f" "$1"
    call "$broken" "$f" "$2"
    if [ "$call_rc" = "$3" ] && [ "$(cat "$tmp/call.out")" = "$4" ] && [ "$(cat "$tmp/call.err")" = "$5" ] && [ "$call_secs" -le 2 ]; then ok "$6"; else bad "$6 (rc $call_rc after ${call_secs}s)"; fi
}
json='{"hookSpecificOutput":{"hookEventName":"PreToolUse"}}'
unchanged 'exit 0' "$p" 0 '' '' "control: a check that allows passes unchanged and at once"
unchanged 'echo no >&2; exit 2' "$p" 2 '' 'no' "control: a check that refuses passes unchanged"
unchanged "printf '%s\\n' '$json'; exit 0" "$p" 0 "$json" '' "control: a check that allows and prints JSON passes unchanged"
unchanged 'cat' "$p" 0 "$p" '' "control: a check that reads its input passes unchanged"
unchanged 'cat' '[1]' 0 '[1]' '' "control: a check that reads a payload that is no tool call passes unchanged"
stand_in "$broken" "$f" "printf '%s\\n' '$json'; kill -s TERM \$\$"
call "$broken" "$f" "$p"
refused "$f" "it ended with code 143" "no answer: a check that prints and then dies is refused"
rm -f "$mark"
unchanged "sleep 40 >/dev/null 2>&1 & echo \$! > '$mark'; exit 0" "$p" 0 '' '' "control: an allow with a child left behind passes"
if gone "$mark"; then ok "no answer: the child an ended check left behind is ended"; else bad "no answer: the child an ended check left behind still runs"; fi

mutate() {
    rm -rf "$tmp/nm"
    cp -R "$short" "$tmp/nm"
    sed "$1" "$short/$wrapper" > "$tmp/nm/$wrapper"
    ! cmp -s "$short/$wrapper" "$tmp/nm/$wrapper" || bad "mutant: nothing was mutated ($1)"
    rm -f "$mark"
}
IFS= read -r no_watcher <<'SED'
s/^    (sleep "\$left".*&$/    : \&/
SED
mutate "$no_watcher"
stand_in "$tmp/nm" "$f" "sleep 6; exit 0"
call "$tmp/nm" "$f" "$p"
want 0 "$call_rc" "mutant: without the watcher a slow check is waited for and lets the call run"
IFS= read -r code_passed <<'SED'
s/refuse "it ended with code \$rc"$/verdict=$rc; exit "$rc"/
SED
mutate "$code_passed"
stand_in "$tmp/nm" "$f" 'kill -s TERM $$'
call "$tmp/nm" "$f" "$p"
want 143 "$call_rc" "mutant: with the code passed on, a killed check lets the call run"
IFS= read -r one_process <<'SED'
s/kill -KILL -- "-\$group"/kill -KILL "$group"/
SED
mutate "$one_process"
stand_in "$tmp/nm" "$f" "$hang"
call "$tmp/nm" "$f" "$p"
if [ ! -s "$mark" ] || gone "$mark"; then bad "mutant: ending the check without its child left no process"; else ok "mutant: ending the check without its child leaves the child running"; fi
for pid in $([ ! -f "$mark" ] || echo "$(< "$mark")"); do kill -KILL "$pid" 2>/dev/null; done
rm -rf "$tmp/nm"
cp -R "$GUARD" "$tmp/nm"
IFS= read -r watcher_alone <<'SED'
s/kill -KILL -- "-\$watcher"/kill -KILL "$watcher"/
SED
sed "$watcher_alone" "$GUARD/$wrapper" > "$tmp/nm/$wrapper"
! cmp -s "$GUARD/$wrapper" "$tmp/nm/$wrapper" || bad "mutant: nothing was mutated (watcher)"
rm -f "$naps"
stand_in "$tmp/nm" "$f" "$waits"
call "$tmp/nm" "$f" "$p" "$tmp/spy:$PATH"
if [ ! -s "$naps" ] || gone "$naps"; then bad "mutant: ending the watcher alone left no sleep"; else ok "mutant: ending the watcher alone leaves its sleep running"; fi
for pid in $([ ! -f "$naps" ] || echo "$(< "$naps")"); do kill -KILL "$pid" 2>/dev/null; done

# shellcheck disable=SC2016
plugin_file='"\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_/-]+\.sh"'
only_plugin_files() {
    jq -e --arg shape "\Abash $plugin_file( --himmel-skip| $plugin_file)*\z" '[.hooks[][].hooks[]]
        | all(.[]; .type == "command" and (.command | test($shape)))' "$1" >/dev/null
}
if only_plugin_files "$GUARD/hooks/hooks.json"; then ok "hooks.json starts only the plugin's own files"; else bad "hooks.json starts something outside the plugin"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; cat \"${CLAUDE_PROJECT_DIR}/x\""' "$GUARD/hooks/hooks.json" >"$tmp/second-reach.json"
if ! grep -q 'CLAUDE_PROJECT_DIR}/x' "$tmp/second-reach.json"; then bad "second-reach fixture not written"; elif only_plugin_files "$tmp/second-reach.json"; then bad "a second reach into CLAUDE_PROJECT_DIR is accepted"; else ok "a second reach into CLAUDE_PROJECT_DIR is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; cat .claude/settings.json"' "$GUARD/hooks/hooks.json" >"$tmp/relative-reach.json"
if ! grep -q 'cat .claude/settings.json' "$tmp/relative-reach.json"; then bad "relative-reach fixture not written"; elif only_plugin_files "$tmp/relative-reach.json"; then bad "a relative reach into the project is accepted"; else ok "a relative reach into the project is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; bash ./scripts/check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/script-reach.json"
if ! grep -q './scripts/check.sh' "$tmp/script-reach.json"; then bad "script-reach fixture not written"; elif only_plugin_files "$tmp/script-reach.json"; then bad "a relative project script is accepted"; else ok "a relative project script is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; bash ./check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/cwd-reach.json"
if ! grep -q 'bash ./check.sh' "$tmp/cwd-reach.json"; then bad "cwd-reach fixture not written"; elif only_plugin_files "$tmp/cwd-reach.json"; then bad "a script from the working directory is accepted"; else ok "a script from the working directory is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "\nbash ./check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/line-reach.json"
if ! grep -qF '\nbash ./check.sh' "$tmp/line-reach.json"; then bad "line-reach fixture not written"; elif only_plugin_files "$tmp/line-reach.json"; then bad "a second line in a hook command is accepted"; else ok "a second line in a hook command is refused"; fi

command -v claude >/dev/null 2>&1 || { echo "SKIP: claude CLI not installed (install checks)"; exit $fail; }
export HOME="$tmp/home"
mkdir -p "$HOME"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
unset CLAUDE_PROJECT_DIR

claude plugin marketplace add "$MARKET" >"$tmp/add.log" 2>&1 || { cat "$tmp/add.log"; bad "marketplace add"; }
claude plugin install himmel-guard@himmel >"$tmp/inst.log" 2>&1 || { cat "$tmp/inst.log"; bad "plugin install himmel-guard@himmel"; exit 1; }

hook=$(find "$HOME/.claude/plugins" -type f -name block-destructive-commands.sh -path '*himmel-guard*' 2>/dev/null | head -1)
[ -n "$hook" ] || { bad "hook not present in the installed plugin"; exit 1; }
case "$hook" in "$tmp"/*) ok "install landed under the test root";; *) bad "install resolved outside the test root: $hook"; exit 1;; esac
root=$(cd "$(dirname "$hook")/.." && pwd)
export CLAUDE_PLUGIN_ROOT="$root"

cmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$root/hooks/hooks.json")
if only_plugin_files "$root/hooks/hooks.json"; then ok "the installed hooks.json starts only the plugin's own files"; else bad "the installed hooks.json starts something outside the plugin"; fi
ver=$(jq -r '.version // empty' "$root/.claude-plugin/plugin.json")
if [ -n "$ver" ]; then ok "own version $ver"; else bad "no own version"; fi

run() { printf '%s' "$1" | sh -c "$cmd" >/dev/null 2>"$tmp/err"; echo $?; }

rc=$(run '{"tool_name":"Bash","tool_input":{"command":"rm -rf /tmp/himmel-guard-fixture"}}')
want 2 "$rc" "rm -rf denied (rc 2)"
rc=$(run '{"tool_name":"Bash","tool_input":{"command":"bash -c \"rm -rf /tmp/himmel-guard-fixture\""}}')
want 2 "$rc" "wrapped rm -rf denied (unwrap lib loads)"
q="'"
# shellcheck disable=SC1003 # a lone backslash, not an escaped quote
bs='\'
ansic_word=$(
    . "$root/hooks/lib/shell-tokenize.sh" || exit 1
    st_tokenize "cat \$${q}${bs}${q}${q} x" || exit 1
    printf '%s' "${ST_W[1]}"
)
if [ "$ansic_word" = "$q" ]; then ok "an ANSI-C quoted quote decodes to a quote"; else bad "an ANSI-C quoted quote decodes to a quote (got [$ansic_word])"; fi
rendered=$(
    . "$root/hooks/lib/guard-unwrap.sh" || exit 1
    st_tokenize "echo \"it${q}s\"" || exit 1
    _gu_render_word 1
    printf '%s' "$GU_RW"
)
if [ "$rendered" = "${q}it${q}${bs}${q}${q}s${q}" ]; then ok "a quoted word with a quote renders as one single-quoted word"; else bad "a quoted word with a quote renders as one single-quoted word (got [$rendered])"; fi
hd_subst() {
    (
        . "$root/hooks/lib/shell-tokenize.sh" || exit 1
        st_tokenize "$1" || exit 1
        printf '%s' "$ST_SUBST"
    )
}
# shellcheck disable=SC2016 # the dollar is literal heredoc text
live=$(hd_subst "cat <<EOF"$'\n''${x@P}'$'\nEOF')
if [ "$live" = 1 ]; then ok "a live dollar in an unquoted heredoc body marks the command as substituting"; else bad "a live dollar in an unquoted heredoc body marks the command as substituting (got [$live])"; fi
# shellcheck disable=SC2016 # the dollar is literal heredoc text
lit=$(hd_subst "cat <<EOF"$'\n''\${x}'$'\nEOF')
if [ "$lit" = 0 ]; then ok "an escaped dollar in an unquoted heredoc body does not"; else bad "an escaped dollar in an unquoted heredoc body does not (got [$lit])"; fi
rc=$(run '{"tool_name":"Bash","tool_input":{"command":"ls /tmp"}}')
want 0 "$rc" "benign command allowed"
rc=$(run '{"tool_name":"Bash"')
want 2 "$rc" "malformed input fails closed"

for f in $FENCES; do
    want 1 "$(runs "$foreign" "$(tool_for "$f")" "$(payload_for "$f")" "$f" "$root/hooks/hooks.json:$root")" "installed copy: $f denies"
done

exit $fail
