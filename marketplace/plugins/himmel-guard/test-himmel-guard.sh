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
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash block-docker-priv\u0065sc.sh"}]}]}}' > "$adopted/.claude/settings.json"
want 0 "$(runs "$adopted" Bash "$(payload_for block-docker-privesc)" block-docker-privesc "$guard_spec")" "an escaped guard name in a project hook still prevents a duplicate"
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

# shellcheck disable=SC2016
dedupe='if grep -qs '\''block-destructive-commands.sh'\'' "$CLAUDE_PROJECT_DIR/.claude/settings.json"; then exit 0; fi; '
plugin_file='"\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_/-]+\.sh"'
only_dedupe() {
    jq -e --arg d "$dedupe" --arg shape "\Abash $plugin_file( --himmel-skip| $plugin_file)*\z" '[.hooks[][].hooks[]]
        | ([.[] | select((.command // "") | startswith($d))] | length) <= 1
        and all(.[]; .type == "command" and (.command | ltrimstr($d) | test($shape)))' "$1" >/dev/null
}
if only_dedupe "$GUARD/hooks/hooks.json"; then ok "hooks.json reaches the project only for the dedupe check"; else bad "hooks.json reaches into CLAUDE_PROJECT_DIR beyond the dedupe check"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; cat \"${CLAUDE_PROJECT_DIR}/x\""' "$GUARD/hooks/hooks.json" >"$tmp/second-reach.json"
if ! grep -q 'CLAUDE_PROJECT_DIR}/x' "$tmp/second-reach.json"; then bad "second-reach fixture not written"; elif only_dedupe "$tmp/second-reach.json"; then bad "a second reach into CLAUDE_PROJECT_DIR is accepted"; else ok "a second reach into CLAUDE_PROJECT_DIR is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; cat .claude/settings.json"' "$GUARD/hooks/hooks.json" >"$tmp/relative-reach.json"
if ! grep -q 'cat .claude/settings.json' "$tmp/relative-reach.json"; then bad "relative-reach fixture not written"; elif only_dedupe "$tmp/relative-reach.json"; then bad "a relative reach into the project is accepted"; else ok "a relative reach into the project is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; bash ./scripts/check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/script-reach.json"
if ! grep -q './scripts/check.sh' "$tmp/script-reach.json"; then bad "script-reach fixture not written"; elif only_dedupe "$tmp/script-reach.json"; then bad "a relative project script is accepted"; else ok "a relative project script is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "; bash ./check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/cwd-reach.json"
if ! grep -q 'bash ./check.sh' "$tmp/cwd-reach.json"; then bad "cwd-reach fixture not written"; elif only_dedupe "$tmp/cwd-reach.json"; then bad "a script from the working directory is accepted"; else ok "a script from the working directory is refused"; fi
jq '.hooks.PreToolUse[1].hooks[0].command += "\nbash ./check.sh"' "$GUARD/hooks/hooks.json" >"$tmp/line-reach.json"
if ! grep -qF '\nbash ./check.sh' "$tmp/line-reach.json"; then bad "line-reach fixture not written"; elif only_dedupe "$tmp/line-reach.json"; then bad "a second line in a hook command is accepted"; else ok "a second line in a hook command is refused"; fi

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
if only_dedupe "$root/hooks/hooks.json"; then ok "the installed hooks.json reaches the project only for the dedupe check"; else bad "the installed hooks.json reaches into the project beyond the dedupe check"; fi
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
