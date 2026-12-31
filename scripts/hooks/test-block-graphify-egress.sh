#!/usr/bin/env bash
# Smoke test for block-graphify-egress.sh's COMMAND-POSITION gate.
# Coverage for the corpus x provider policy decision itself lives in
# scripts/guardrails/test-graphify-fence.sh (invokes graphify-fence.sh
# directly); this file only pins the HOOK's own match/no-match boundary.
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

T="$(mktemp -d "${TMPDIR:-/tmp}/himmel-block-graphify-egress.XXXXXX")"
trap 'rm -rf "$T"' EXIT
PROJECT="$T/project"
mkdir -p "$PROJECT/scripts/hooks/lib" "$PROJECT/scripts/guardrails" "$PROJECT/scripts/lib" "$T/luna"
cp "$HOOKS_DIR/../lib/bash-ast.sh" "$HOOKS_DIR/../lib/timeout-bin.sh" "$PROJECT/scripts/lib/"
: > "$T/luna/journal.md"
HOOK="$PROJECT/scripts/hooks/block-graphify-egress.sh"
cp "$HOOKS_DIR/block-graphify-egress.sh" "$HOOK"
cp "$HOOKS_DIR/lib/guard-unwrap.sh" "$HOOKS_DIR/lib/shell-tokenize.sh" "$PROJECT/scripts/hooks/lib/"
cp "$HOOKS_DIR/../guardrails/lib.sh" "$PROJECT/scripts/guardrails/lib.sh"
cat > "$PROJECT/scripts/guardrails/graphify-fence.sh" <<'FENCE_EOF'
#!/usr/bin/env bash
echo "FENCE_INVOKED $1"
exit 0
FENCE_EOF
chmod +x "$PROJECT/scripts/guardrails/graphify-fence.sh"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then ok "14008 every check starts with a language"; else bad "14008 every check starts with a language: got $lang_seen"; fi

run_hook() {
    local cmd="$1"
    local payload
    payload=$(jq -n --arg cmd "$cmd" '{tool_name:"Bash",tool_input:{command:$cmd}}')
    printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$PROJECT" bash "$HOOK"
}

out="$(run_hook "grep -rn graphify $T/luna" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<<"$out"; then
    ok "a bare mention (grep -rn graphify .) does not reach the fence"
else
    bad "bare mention: rc=$rc out=$out"
fi

out="$(run_hook "graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a direct invocation reaches the fence"
else
    bad "direct invocation: rc=$rc out=$out"
fi

out="$(run_hook "rtk proxy graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "13321 an rtk-wrapped invocation reaches the fence"
else
    bad "13321 rtk-wrapped invocation: rc=$rc out=$out"
fi

g="graphify update $T/luna/journal.md --backend claude"
for w in "rtk bypass $g" "rtk run '$g'" "rtk run '$g' 2>&1" "rtk run '$g' # note" "rtk run \"$g \\\"x\\\"\"" "timeout 10 rtk proxy $g" "timeout -k 5 30 rtk proxy $g"; do
    out="$(run_hook "$w" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out" && ! grep -qE 'FENCE_INVOKED.*rtk ' <<<"$out"; then
        ok "13321 reaches the fence: ${w%% "$T"*}"
    else
        bad "13321 ${w%% "$T"*}: rc=$rc out=$out"
    fi
done

out="$(run_hook "env FOO=1 graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "an env-wrapped invocation reaches the fence"
else
    bad "env-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "sudo graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a sudo-wrapped invocation reaches the fence"
else
    bad "sudo-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "timeout 10 graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a timeout-wrapped invocation reaches the fence"
else
    bad "timeout-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "timeout -k 5 30 sudo graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a timeout-with-flags + sudo wrapped invocation reaches the fence"
else
    bad "timeout+flags+sudo wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "command graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a command-wrapped invocation reaches the fence"
else
    bad "command-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "exec graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "an exec-wrapped invocation reaches the fence"
else
    bad "exec-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "setsid graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a setsid-wrapped invocation reaches the fence"
else
    bad "setsid-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "bash scripts/quiet-run.sh lbl -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a quiet-run.sh-tailed invocation reaches the fence"
else
    bad "quiet-run.sh-tailed invocation: rc=$rc out=$out"
fi

out="$(run_hook "setsid nohup bash scripts/quiet-run.sh lbl -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "the setsid+nohup+quiet-run.sh incident shape reaches the fence"
else
    bad "setsid+nohup+quiet-run.sh incident shape: rc=$rc out=$out"
fi

out="$(run_hook "setsid ls -la $T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a setsid-wrapped non-graphify command does not reach the fence"
else
    bad "setsid non-graphify: rc=$rc out=$out"
fi

out="$(run_hook "bash scripts/quiet-run.sh lbl -- ls $T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a quiet-run.sh-tailed non-graphify command does not reach the fence"
else
    bad "quiet-run.sh non-graphify tail: rc=$rc out=$out"
fi

out="$(run_hook "grep -rn graphify ." 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a bare mention (grep -rn graphify .) does not reach the fence (survives the widening)"
else
    bad "bare mention (grep .): rc=$rc out=$out"
fi

out="$(run_hook "bash \"scripts/quiet-run.sh\" lbl -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a double-quoted quiet-run.sh script path reaches the fence [codex-1]"
else
    bad "double-quoted quiet-run.sh script path: rc=$rc out=$out"
fi

out="$(run_hook "bash 'scripts/quiet-run.sh' lbl -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a single-quoted quiet-run.sh script path reaches the fence [codex-1]"
else
    bad "single-quoted quiet-run.sh script path: rc=$rc out=$out"
fi

out="$(run_hook "bash scripts/quiet-run.sh '\"'\"a -- b\" -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "the CR-round-2 adjacent-quoted-segments label reaches the fence [codex-1 round-2]"
else
    bad "adjacent-quoted-segments label: rc=$rc out=$out"
fi

out="$(run_hook "grep -n graphify scripts/quiet-run.sh" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a quiet-run.sh + graphify MENTION with no runner tail does not reach the fence"
else
    bad "quiet-run.sh/graphify mention, no tail: rc=$rc out=$out"
fi

out="$(run_hook "echo \"graphify is cool\"" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a bare mention (echo) does not reach the fence"
else
    bad "bare mention (echo): rc=$rc out=$out"
fi

out="$(run_hook "bash -c 'graphify update $T/luna/journal.md --backend claude'" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
    ok "a bash -c wrapped invocation reaches the fence"
else
    bad "bash -c residual pin: rc=$rc out=$out"
fi

out="$(run_hook "cd $T/luna" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<<"$out"; then
    ok "an unrelated command does not reach the fence"
else
    bad "unrelated command: rc=$rc out=$out"
fi

out="$(run_hook "nice -n 5 graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nice -n 5-wrapped invocation reaches the fence"
else
    bad "nice -n 5-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "nice -5 graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nice -5-wrapped invocation reaches the fence"
else
    bad "nice -5-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "time -p graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a time -p-wrapped invocation reaches the fence"
else
    bad "time -p-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "nohup -- graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nohup ---wrapped invocation reaches the fence"
else
    bad "nohup ---wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "command -p graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a command -p-wrapped invocation reaches the fence"
else
    bad "command -p-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "exec -a name graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "an exec -a name-wrapped invocation reaches the fence"
else
    bad "exec -a name-wrapped invocation: rc=$rc out=$out"
fi

for w in "exec -a 'a b'" "sudo -u 'a b'" "env -C 'x y'" "nice -n '1 0'" \
         "timeout -s 'K L' 5" "time -o 'a b'" "stdbuf -o 'a b'" "sudo -u 'a b'c" \
         "sudo -u \$'a b'" "sudo -u'a b c'" "exec -a \"a b\""; do
    out="$(run_hook "$w graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
        ok "a $w-wrapped invocation reaches the fence"
    else
        bad "$w-wrapped invocation: rc=$rc out=$out"
    fi
done
out="$(run_hook "sudo -u 'a b' ls graphify" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a sudo-wrapped command with a graphify word is routed (the model does not unwrap sudo; over-routing is harmless)"
else
    bad "quoted-value wrapper around ls: rc=$rc out=$out"
fi

out="$(run_hook "nice --adj 5 graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nice --adj 5 (abbreviated --adjustment)-wrapped invocation reaches the fence"
else
    bad "nice --adj 5-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "time --o $T/timing.out graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a time --o (abbreviated --output)-wrapped invocation reaches the fence"
else
    bad "time --o-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "time --for %e graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a time --for (abbreviated --format)-wrapped invocation reaches the fence"
else
    bad "time --for-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "stdbuf -oL graphify update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<< "$out"; then
    ok "a stdbuf -oL-wrapped invocation reaches the fence"
else
    bad "stdbuf -oL-wrapped invocation: rc=$rc out=$out"
fi

out="$(run_hook "nice -n 5 ls -la $T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nice -n 5-wrapped non-graphify command does not reach the fence"
else
    bad "nice -n 5 non-graphify: rc=$rc out=$out"
fi

out="$(run_hook "nice --adj 5 ls -la $T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a nice --adj 5-wrapped non-graphify command does not reach the fence"
else
    bad "nice --adj 5 non-graphify: rc=$rc out=$out"
fi

out="$(run_hook "stdbuf -oL ls -la $T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "a stdbuf -oL-wrapped non-graphify command does not reach the fence"
else
    bad "stdbuf -oL non-graphify: rc=$rc out=$out"
fi

out="$(run_hook "time -p echo graphify" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<< "$out"; then
    ok "graphify as an echo argument under time -p does not reach the fence"
else
    bad "time -p echo graphify: rc=$rc out=$out"
fi

while IFS= read -r shape; do
    out="$(run_hook "$shape update $T/luna/journal.md --backend claude" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then
        ok "a ){-bearing program path reaches the fence: $shape"
    else
        bad "){ program path: $shape rc=$rc out=$out"
    fi
done <<'SHAPES_EOF'
/tmp/a){/graphify
"/tmp/a){/graphify"
'/tmp/a){/graphify'
c:/a){/graphify
sudo /tmp/a){/graphify
env FOO=1 /tmp/a){/graphify
echo a ; /tmp/a){/graphify
SHAPES_EOF

nl=$'\n'
not_routed() {
    out="$(run_hook "$2" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && ! grep -q FENCE_INVOKED <<<"$out"; then ok "$1"; else bad "$1: rc=$rc out=$out"; fi
}
routed() {
    out="$(run_hook "$2" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && grep -q FENCE_INVOKED <<<"$out"; then ok "$1"; else bad "$1: rc=$rc out=$out"; fi
}
not_routed "a jq string naming graphify is data" "jq '.[] | graphify update x' notes.json"
not_routed "a gh --jq string naming graphify is data" "gh run view 5 --json jobs --jq '(.jobs | graphify query q)'"
not_routed "a heredoc body naming graphify is data" "cat <<'EOF' > notes.txt${nl}graphify update x${nl}EOF"
routed "a heredoc into bash runs graphify" "bash <<'EOF'${nl}graphify update $T/luna/journal.md --backend claude${nl}EOF"
routed "a heredoc into sh -s runs graphify" "sh -s <<EOF${nl}graphify update $T/luna/journal.md --backend claude${nl}EOF"
routed "a bash --rcfile heredoc runs graphify" "bash --rcfile /dev/null <<'EOF'${nl}graphify update $T/luna/journal.md --backend claude${nl}EOF"
routed "a bash --init-file -c body runs graphify" "bash --init-file /dev/null -c 'true; graphify update $T/luna/journal.md --backend claude'"
routed "an rbash --rcfile heredoc runs graphify" "rbash --rcfile /dev/null <<'EOF'${nl}graphify update $T/luna/journal.md --backend claude${nl}EOF"
routed "an rbash --init-file -c body runs graphify" "rbash --init-file /dev/null -c 'true; graphify update $T/luna/journal.md --backend claude'"
routed "a python3 heredoc os.system runs graphify" "python3 - <<'EOF'${nl}import os${nl}os.system('graphify update $T/luna/journal.md --backend claude')${nl}EOF"
routed "a perl -e system runs graphify" "perl -e 'system(q(graphify update $T/luna/journal.md --backend claude))'"
not_routed "a heredoc into bash without graphify stays skipped" "bash <<'EOF'${nl}ls /tmp${nl}EOF"
routed "a graphify command right of a pipe and a cd reaches the fence" "echo x | cd sub && graphify update $T/luna/journal.md --backend claude"
routed "a graphify command behind || reaches the fence" "cd R || cd V && graphify update $T/luna/journal.md --backend claude"
routed "an eval body reaches the fence" "eval 'graphify update $T/luna/journal.md --backend claude'"
routed "a quoted part of the word (g'raphify') reaches the fence" "g'raphify' update luna/journal.md --backend claude"
routed "empty single quotes in the word (graph''ify) reach the fence" "graph''ify update luna/journal.md --backend claude"
routed "empty double quotes in the word (graph\"\"ify) reach the fence" "graph\"\"ify update luna/journal.md --backend claude"
routed "a backslash in the word (gra\\phify) reaches the fence" "gra\\phify update luna/journal.md --backend claude"
routed "a line continuation in the word (gra\\<newline>phify) reaches the fence" "gra\\${nl}phify update luna/journal.md --backend claude"
not_routed "a quote-split word that is not graphify stays skipped" "ls ''$T"

routed "env NAME='x; graphify ...' prog reaches the fence" "env NAME='x; graphify update $T/luna/journal.md --backend claude' prog"
routed "env -i NAME='x; graphify ...' prog reaches the fence" "env -i NAME='x; graphify update $T/luna/journal.md --backend claude' prog"
routed "command env NAME='x; graphify ...' prog reaches the fence" "command env NAME='x; graphify update $T/luna/journal.md --backend claude' prog"
routed "timeout env NAME='x; graphify ...' prog reaches the fence" "timeout 5 env NAME='x; graphify update $T/luna/journal.md --backend claude' prog"
routed "bash -c env NAME='x; graphify ...' prog reaches the fence" "bash -c \"env NAME='x; graphify update $T/luna/journal.md --backend claude' prog\""
routed "env NAME=1 graphify still reaches the fence" "env NAME=1 graphify update $T/luna/journal.md --backend claude"
not_routed "env NAME=ok prog stays skipped" "env NAME=ok prog $T/luna/graphify-notes.md"

NOSH="$T/no-shfmt-bin"; mkdir -p "$NOSH"
oifs=$IFS; IFS=:
for d in $PATH; do
    for t in "$d"/*; do
        case "${t##*/}" in shfmt) ;; *) [ -e "$NOSH/${t##*/}" ] || ln -s "$t" "$NOSH/${t##*/}" 2>/dev/null ;; esac
    done
done
IFS=$oifs
run_hook_nosh() {
    jq -n --arg cmd "$1" '{tool_name:"Bash",tool_input:{command:$cmd}}' | PATH="$NOSH" CLAUDE_PROJECT_DIR="$PROJECT" bash "$HOOK" 2>&1
}
out="$(run_hook_nosh "graphify update $T/luna/journal.md")"; rc=$?
if [ "$rc" -eq 2 ] && grep -q shfmt <<<"$out"; then ok "no shfmt: a graphify command is denied and the message names shfmt"; else bad "no shfmt graphify: rc=$rc out=$out"; fi
out="$(run_hook_nosh "ls /tmp")"; rc=$?
if [ "$rc" -eq 0 ]; then ok "no shfmt: a command without graphify is not denied"; else bad "no shfmt ls: rc=$rc out=$out"; fi

# shellcheck disable=SC2016 # $1/$5 belong to the stub
mkdir -p "$T/slow-model" && printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\ncase "$5" in jq) exit 124 ;; esac\nexit 0\n' >"$T/slow-model/timeout" && chmod +x "$T/slow-model/timeout"
out="$(jq -n --arg cmd "grep -rn graphify $T/luna" '{tool_name:"Bash",tool_input:{command:$cmd}}' | XDG_STATE_HOME="$T/state" PATH="$T/slow-model:$PATH" CLAUDE_PROJECT_DIR="$PROJECT" bash "$HOOK" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -q 'timed out' <<<"$out"; then ok "a timed-out command model denies a command that mentions graphify"; else bad "timed-out model: rc=$rc out=$out"; fi

mkdir -p "$T/stuck-jq" && printf '#!/usr/bin/env bash\ncase "$*" in *"def positions("*) exec sleep 60 ;; esac\nexec %s "$@"\n' "$(command -v jq)" >"$T/stuck-jq/jq" && chmod +x "$T/stuck-jq/jq"
# shellcheck source=../lib/timeout-bin.sh
. "$HOOKS_DIR/../lib/timeout-bin.sh" 2>/dev/null
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    t0=$(date +%s)
    out="$(jq -n --arg cmd "grep -rn graphify $T/luna; echo $(head -c 12288 /dev/zero | tr '\0' x)" '{tool_name:"Bash",tool_input:{command:$cmd}}' | XDG_STATE_HOME="$T/state" PATH="$T/stuck-jq:$PATH" CLAUDE_PROJECT_DIR="$PROJECT" "$_TIMEOUT_BIN" -k 2 30 bash "$HOOK" 2>&1)"; rc=$?
    el=$(($(date +%s) - t0))
    if [ "$rc" -eq 2 ] && grep -q 'timed out' <<<"$out" && [ "$el" -lt 15 ]; then ok "a large command that mentions graphify is denied inside the 15 s entry timeout (${el}s)"; else bad "large command: rc=$rc ${el}s out=$out"; fi
else
    echo "WARN large graphify command row skipped: no timeout(1)"
fi

cat > "$PROJECT/scripts/guardrails/graphify-fence.sh" <<'FENCE_EOF'
#!/usr/bin/env bash
echo "graphify-fence: DENY fake reason" >&2
exit 2
FENCE_EOF
out="$(run_hook "cd $T/luna && graphify query q" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -q 'DENY fake reason' <<<"$out" && grep -qF 'bash scripts/graphify/worker-graph.sh query "<question>"' <<<"$out" \
    && grep -qF 'bash scripts/graphify/worker-graph.sh explain "<symbol>"' <<<"$out" \
    && grep -qF 'bash scripts/graphify/worker-graph.sh path "<A>" "<B>"' <<<"$out"; then
    ok "a fence denial keeps its reason and names worker-graph.sh"
else
    bad "denial hint: rc=$rc out=$out"
fi

for verb in "query q journal.md" "explain journal.md"; do
    out="$(run_hook "cd $T/luna && bash scripts/graphify/worker-graph.sh $verb" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        ok "worker-graph.sh passes the hook after a cd ($verb)"
    else
        bad "wrapper ($verb): worker-graph rc=$rc out=$out"
    fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
