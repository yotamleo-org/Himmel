#!/usr/bin/env bash
# PreToolUse hook (Bash|PowerShell) - NARROW data-egress fence for `graphify`
# Fast-exits 0 for every command that is not a
# graphify invocation; for a graphify command it delegates the corpus x
# provider x purpose decision to scripts/guardrails/graphify-fence.sh and
# propagates its verdict (fence exit 2 = deny, surfaced to Claude via stderr).
#
# Hook I/O contract (mirrors block-read-secrets.sh): input is JSON on stdin.
#   exit 0 - allow (default)
#   exit 2 - block; stderr is shown to Claude and the user
#
# The egress policy + all fail-closed logic live in the fence; this hook only
# does the stdin parse + the word-boundary graphify gate.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-graphify-egress.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
_raw_decide() {
    case "$1" in
        *graphify*)
            echo "block-graphify-egress: unparseable tool input mentions graphify; refusing (fail-closed). Install jq / fix the payload or comment the hook." >&2
            exit 2
            ;;
        *) exit 0 ;;
    esac
}

input=$(cat)

if ! command -v jq >/dev/null 2>&1; then
    _raw_decide "$input"
fi

if ! tool=$(printf '%s' "$input" | jq -r 'if type == "object" then .tool_name // empty else empty end' 2>/dev/null); then
    _raw_decide "$input"
fi

case "$tool" in
    Bash|PowerShell) ;;
    *) exit 0 ;;
esac

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -n "$cmd" ] || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null; then
    echo "block-graphify-egress: cannot source guardrails/lib.sh — refusing to evaluate" >&2
    exit 2
fi
guard_cmdpos_grammar
CMDPOS='(^|[|;&(`]|[)][[:space:]]*[{])[[:space:]]*(('"$ASSIGN"'|'"$EXEPFX"'(sudo([[:space:]]+'"$CMDFLG"'('"$CMDVAL"')?)*|setsid([[:space:]]+'"$CMDFLG"')*|stdbuf([[:space:]]+'"$CMDFLG"'('"$CMDVAL"')?)*|env([[:space:]]+('"$CMDFLG"'('"$CMDVAL"')?|'"$ASSIGN"'))*|timeout([[:space:]]+('"$CMDFLG"'('"$CMDVAL"')?))*'"$CMDVAL"'|nice([[:space:]]+(-n'"$CMDVAL"'|--a[a-z-]*'"$CMDVAL"'|'"$CMDFLG"'))*|time([[:space:]]+(-[of]'"$CMDVAL"'|--o[a-z-]*'"$CMDVAL"'|--f[a-z-]*'"$CMDVAL"'|'"$CMDFLG"'))*|exec([[:space:]]+(-a'"$CMDVAL"'|'"$CMDFLG"'))*|command([[:space:]]+'"$CMDFLG"')*|nohup([[:space:]]+--)?|builtin|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*))[[:space:]]+)*'"$EXEPFX"
if [ "$tool" = Bash ] && [[ $cmd == *rtk* ]]; then
    # shellcheck source=lib/guard-unwrap.sh
    . "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh" 2>/dev/null || { echo "block-graphify-egress: cannot load lib/guard-unwrap.sh - refusing to evaluate" >&2; exit 2; }
    guard_drop_rtk "$cmd"; cmd=$GU_NO_RTK
fi
cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;' | LC_ALL=C tr -d "'\"\\\\")
case "$cmd_nq" in
    *graphify*) ;;
    *) exit 0 ;;
esac

cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')
QUIETRUN_TAIL='quiet-run\.sh.*[^[:alnum:]_.-]graphify(\.exe)?([^[:alnum:]_.-]|$)'
cmdpos_hit=$(printf '%s\n%s' "$cmd_lc" "$cmd_nq" | grep -E "${CMDPOS}graphify(\.exe)?([^[:alnum:]_.-]|\$)")
quietrun_hit=$(printf '%s\n%s' "$cmd_lc" "$cmd_nq" | grep -E "$QUIETRUN_TAIL")
route=no
if [ -n "$cmdpos_hit" ] || [ -n "$quietrun_hit" ]; then
    route=yes
fi

if [ "$tool" != PowerShell ]; then
    lib="$SCRIPT_DIR/../lib/bash-ast.sh"
    # shellcheck source=../lib/bash-ast.sh
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        echo "block-graphify-egress: cannot load $lib - refusing to evaluate" >&2
        exit 2
    fi
    # swallow-ok: read -d '' on a literal heredoc always returns 1 at EOF
IFS= read -r -d '' GA_JQ <<'GA_JQ_EOF' || true
def lcs: (. // "") | ascii_downcase;
def base: lcs | sub("^.*[/\\\\]"; "") | sub("\\.exe$"; "");
def isg: .t == "lit" and (.v | base) == "graphify";
def interp: ((.prog // "") | base) | test("^(bash|sh|zsh|dash|ksh|rbash|mksh|ash|fish|csh|tcsh|busybox|python[0-9.]*|pypy[0-9]*|perl[0-9.]*|ruby[0-9.]*|node|nodejs|deno|bun|awk|gawk|mawk|nawk|php[0-9.]*|lua[0-9.]*|tclsh[0-9.]*|osascript)$");
def unread: (.opaque != null) or (interp and (.body == null));
def shellish: .prog | IN("cmd", "cmd.exe", "powershell", "pwsh", "powershell.exe", "pwsh.exe");
def split_words:
  [.[] | if .t == "lit" then (.v | split(" ") | map(select(length > 0) | {t: "lit", v: ., raw: .})) else [.] end] | add // [];
def words: if shellish then (.argv | split_words) else .argv end;
def quiet($w): [range(0; $w | length) | select($w[.].t == "lit" and ($w[.].v | lcs | contains("quiet-run")))] | first;
def tail_has($w; $q): $q != null and any($w[$q + 1:][]; isg);
def flagprog: (.prog // "") | startswith("-");
def viaenv: (.via // []) | any(. == "env");
if any(.[];
     ((.prog | base) == "graphify")
     or (words as $w | any($w[1:][]; isg) and ((.opaque != null) or shellish or flagprog))
     or (words as $w | tail_has($w; quiet($w))))
then "route"
elif any(.[]; unread or viaenv) then "legacy"
else "skip" end
GA_JQ_EOF
    ast_rc=0
    pos=$(BASH_AST_MAX_S=10 bash_ast_positions "$cmd" 2>/dev/null) || ast_rc=$? # swallow-ok: the rc is read next
    case "$ast_rc" in
        0)
            # swallow-ok: a jq failure keeps the legacy regex route, never weaker
            if verdict=$(printf '%s' "$pos" | jq -r "$GA_JQ" 2>/dev/null); then
                [ "$verdict" = route ] && route=yes
                [ "$verdict" = skip ] && route=no
            fi
            ;;
        2)
            echo "block-graphify-egress: shfmt not on PATH, so this command that mentions graphify cannot be read; refusing. Install shfmt (a station install goes to a test VM first) or comment the hook." >&2
            exit 2
            ;;
        5)
            echo "block-graphify-egress: the command model timed out, so this command that mentions graphify cannot be read; refusing. Split the command." >&2
            exit 2
            ;;
    esac
fi

[ "$route" = yes ] || exit 0

tool_cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)

FENCE="$SCRIPT_DIR/../guardrails/graphify-fence.sh"
[ -f "$FENCE" ] || exit 0

if [ -n "$tool_cwd" ]; then
    export GRAPHIFY_TOOL_CWD="$tool_cwd"
else
    unset GRAPHIFY_TOOL_CWD
fi
err_file=$(mktemp "${TMPDIR:-/tmp}/graphify-egress-err.XXXXXX") || exit 2
bash "$FENCE" "$cmd" 2>"$err_file"
rc=$?
cat "$err_file" >&2
rm -f "$err_file"
if [ "$rc" -eq 2 ]; then
    echo "block-graphify-egress: for read-only queries use: (no cd, no relative target)" >&2
    echo "  bash scripts/graphify/worker-graph.sh query \"<question>\"" >&2
    echo "  bash scripts/graphify/worker-graph.sh explain \"<symbol>\"" >&2
    echo "  bash scripts/graphify/worker-graph.sh path \"<A>\" \"<B>\"" >&2
fi
exit "$rc"
