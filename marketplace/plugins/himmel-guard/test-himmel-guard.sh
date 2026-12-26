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
    marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh:fences/hooks/block-busy-loop.sh \
    marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh:fences/hooks/block-token-shaped-web-query.sh \
    scripts/hooks/lib/hook-jq.sh:fences/hooks/lib/hook-jq.sh \
    scripts/hooks/lib/guard-unwrap.sh:fences/hooks/lib/guard-unwrap.sh \
    scripts/hooks/lib/shell-tokenize.sh:fences/hooks/lib/shell-tokenize.sh \
    scripts/lib/bash-ast.sh:fences/lib/bash-ast.sh \
    scripts/lib/timeout-bin.sh:fences/lib/timeout-bin.sh \
    scripts/lib/himmel-scope.sh:lib/himmel-scope.sh; do
    edit=
    [ "${pair%%:*}" != scripts/hooks/block-docker-privesc.sh ] || edit='s/^set -euo pipefail$/set -uo pipefail/'
    if [ -s "$GUARD/hooks/${pair#*:}" ] && cmp -s <(code_of "$REPO/${pair%%:*}" | sed "$edit") <(code_of "$GUARD/hooks/${pair#*:}"); then ok "same code: ${pair#*:}"; else bad "copy drifted from ${pair%%:*}"; fi
done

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

like="$tmp/himmel-like"
foreign="$tmp/foreign"
mkdir -p "$like/.claude" "$like/scripts" "$foreign" "$tmp/profile-home"
cp -R "$REPO/scripts/hooks" "$REPO/scripts/lib" "$REPO/scripts/guardrails" "$like/scripts/"
jq -n '{enabledPlugins:{"himmel-ops@himmel":true},hooks:{PreToolUse:[{matcher:"Bash|PowerShell",hooks:[{type:"command",command:"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-destructive-commands.sh\""}]}]}}' > "$like/.claude/settings.json"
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
            printf '%s' "$payload" | (cd "$project" && env -u HANDOVER_DIR -u HIMMEL_WORKER -u CLAUDE_CONFIG_DIR \
                HOME="$tmp/profile-home" HIMMEL_REPO="$like" CLAUDE_PROJECT_DIR="$project" CLAUDE_PLUGIN_ROOT="$root" \
                sh -c "$cmd") >/dev/null 2>&1 || rc=$?
            [ "$rc" = 2 ] && n=$((n + 1))
        done < <(jq -r --arg t "$tool" --arg f "$fence.sh" \
            '.hooks.PreToolUse[]? | select(.matcher as $m | $m == "*" or ($t | test("^(" + $m + ")$"))) | .hooks[].command | select(contains($f))' "$file")
    done
    echo "$n"
}

bash_payload() { jq -nc --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
spin="while :; do"
spin="$spin :; done"
token="ghp_$(printf 'a1%.0s' {1..18})"
FENCES="block-destructive-commands block-docker-privesc block-infra-destroy block-busy-loop block-token-shaped-web-query"
payload_for() {
    case "$1" in
        block-destructive-commands) bash_payload "rm -rf /tmp/himmel-guard-fixture" ;;
        block-docker-privesc) bash_payload "docker run --privileged alpine true" ;;
        block-infra-destroy) bash_payload "terraform destroy" ;;
        block-busy-loop) bash_payload "$spin" ;;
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

jq -n '{hooks:{Stop:[{hooks:[{type:"command",command:"node run-hook-with-bash.js x.sh"}]}]},permissions:{allow:["Bash(bash block-busy-loop.sh)"]}}' > "$adopted/.claude/settings.json"
for f in block-busy-loop block-token-shaped-web-query; do
    want 1 "$(runs "$adopted" "$(tool_for "$f")" "$(payload_for "$f")" "$f" "$guard_spec")" "adopted repo without himmel-ops enabled, hook name only in permissions: guard still runs $f"
done

jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"bash block-docker-privesc.sh"}]}]}}' > "$adopted/.claude/settings.json"
ps=$(payload_for block-docker-privesc | jq -c '.tool_name = "PowerShell"')
want 1 "$(runs "$adopted" PowerShell "$ps" block-docker-privesc "$guard_spec")" "project hook for Bash only: guard still runs on PowerShell"
jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",if:"Bash(git *)",command:"bash block-docker-privesc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 1 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "project hook narrowed by if: guard still runs"
cp "$registry" "$registry.user"
jq -n --arg p "$foreign" '{plugins:{"himmel-ops@himmel":[{scope:"project",projectPath:$p}]}}' > "$registry"
want 2 "$(runs "$like" Bash "$(payload_for block-busy-loop)" block-busy-loop "$guard_spec" "$ops_spec")" "himmel-ops installed for another project: guard does not stand down"
cp "$registry.user" "$registry"
mv "$registry" "$registry.off"
want 2 "$(runs "$like" Bash "$(payload_for block-busy-loop)" block-busy-loop "$guard_spec" "$ops_spec")" "himmel-ops enabled but not installed: guard does not stand down"
mv "$registry.off" "$registry"

cp -R "$GUARD" "$tmp/mutant"
sed 's/himmel | adopted)/no-such-scope)/' "$GUARD/hooks/translate-tool-call.sh" > "$tmp/mutant/hooks/translate-tool-call.sh"
if cmp -s "$GUARD/hooks/translate-tool-call.sh" "$tmp/mutant/hooks/translate-tool-call.sh"; then bad "mutant: nothing was mutated"; fi
for f in block-docker-privesc block-infra-destroy block-busy-loop block-token-shaped-web-query; do
    want 2 "$(runs "$like" "$(tool_for "$f")" "$(payload_for "$f")" "$f" "$tmp/mutant/hooks/hooks.json:$tmp/mutant" "$ops_spec")" "mutant: without the skip $f runs twice"
done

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
case "$cmd" in *CLAUDE_PROJECT_DIR/scripts*) bad "hooks.json reaches into project scripts";; *) ok "no project script reach";; esac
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
