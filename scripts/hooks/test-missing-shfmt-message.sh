#!/usr/bin/env bash
# Promise: every check that stops because shfmt is missing names the command that installs it on macOS, Ubuntu and Arch.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)" || exit 1
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT

FENCES="$ROOT/marketplace/plugins/himmel-guard/hooks/fences"
bin="$T/bin"
mkdir -p "$bin" "$T/home/.claude" "$T/work/empty"
echo placeholder > "$T/work/.env"
oifs=$IFS; IFS=:
for d in $PATH; do
    for t in "$d"/*; do
        case "${t##*/}" in shfmt) ;; *) [ -e "$bin/${t##*/}" ] || ln -s "$t" "$bin/${t##*/}" 2>/dev/null ;; esac
    done
done
IFS=$oifs
[ -x "$bin/jq" ] && [ ! -e "$bin/shfmt" ] || { echo "FAIL the folder of programs must hold jq and no shfmt"; exit 1; }

pass=0; fail=0
names_it() {
    local label="$1" text="$2" want
    for want in "shfmt" "brew install shfmt" "sudo apt-get install -y shfmt" "sudo pacman -S shfmt"; do
        case "$text" in *"$want"*) ;; *) fail=$((fail + 1)); echo "FAIL $label: no '$want' in: $text"; return ;; esac
    done
    pass=$((pass + 1)); echo "ok   $label"
}
check() {
    local want="$1" hook="$2" cmd="$3" out rc
    out=$(cd "$T/work" && jq -cn --arg c "$cmd" --arg d "$T/work" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
        | env -i HOME="$T/home" CLAUDE_PROJECT_DIR="$T/work" HIMMEL_REPO="$ROOT" XDG_STATE_HOME="$T/state" PATH="$bin" BWIMC_ENGINE=ast "$BASH" "$hook" 2>&1 >/dev/null); rc=$?
    if [ "$rc" != "$want" ]; then fail=$((fail + 1)); echo "FAIL ${hook#"$ROOT"/}: exit $rc, not $want: $out"; return; fi
    names_it "${hook#"$ROOT"/}" "$out"
}

hdoc=$'cat <<EOF\n$(ls)\nEOF'
live=$'cat >> notes.md <<\'EOF\'\n- avoided ~/.claude/settings.json\nEOF'
for dir in "$ROOT/scripts/hooks" "$FENCES/hooks"; do
    check 2 "$dir/block-docker-privesc.sh" 'docker run --rm img sh'
    check 2 "$dir/block-infra-destroy.sh" "$hdoc"
done
check 2 "$ROOT/scripts/hooks/block-bare-qmd-query.sh" 'qmd query words'
check 2 "$ROOT/scripts/hooks/block-git-stash.sh" 'git stash drop'
check 2 "$ROOT/scripts/hooks/block-graphify-egress.sh" 'graphify update notes.md'
check 2 "$ROOT/scripts/hooks/block-read-secrets.sh" 'cd empty && cat .en*'
check 2 "$ROOT/scripts/hooks/block-read-secrets.sh" "grep -n '.env' f{1,2}"
check 2 "$ROOT/scripts/hooks/block-bank-lift-writes.sh" 'echo ls | bash'
check 2 "$ROOT/scripts/hooks/block-edit-live-settings.sh" "$live"
check 2 "$ROOT/scripts/hooks/block-write-into-main-checkout.sh" 'echo x > out.txt'
check 2 "$ROOT/scripts/hooks/guard-bus-store.sh" 'grep -l "bus register failed" notes.txt'
# shellcheck disable=SC2016 # the text of the command
check 2 "$ROOT/scripts/hooks/guard-pr-check-literal.sh" 'for f in a b; do echo "bash scripts/cr/$f.sh" | grep -c x; done'
printf_glob="git grep -n -e pending -- scripts/hooks/*.sh | grep -iE 'write|printf|> *\"\\\$'"
check 2 "$ROOT/scripts/hooks/block-chokepoint-env-prefix.sh" "$printf_glob"
check 0 "$ROOT/scripts/hooks/cadence-approve-engines.sh" 'gh api user'

out=$(jq -cn --arg f "$T/home/.claude/settings.json" --arg d "$T/work" '{hook_event_name:"PreToolUse",tool_name:"Write",tool_input:{file_path:$f,content:"{}"},cwd:$d}' \
    | env -i HOME="$T/home" CLAUDE_PROJECT_DIR="$T/work" PATH="$bin" SHFMT_NOTE=1 "$BASH" "$ROOT/scripts/hooks/block-edit-live-settings.sh" 2>&1 >/dev/null); rc=$?
case "$rc:$out" in
    2:*unbound* | 2:*shfmt*) fail=$((fail + 1)); echo "FAIL a refused Write with SHFMT_NOTE from outside: $out" ;;
    2:*) pass=$((pass + 1)); echo "ok   a refused Write takes no shfmt note from outside" ;;
    *) fail=$((fail + 1)); echo "FAIL a Write to the live settings: exit $rc, not 2: $out" ;;
esac

if ! { mkdir -p "$T/tree/scripts" &&
    cp -R "$ROOT/scripts/hooks" "$ROOT/scripts/lib" "$ROOT/scripts/guardrails" "$ROOT/scripts/harnesses" "$T/tree/scripts/" &&
    rm "$T/tree/scripts/lib/bash-ast.sh"; }; then
    echo "FAIL cannot make a copy without the command reader"
    exit 1
fi
out=$(jq -cn --arg d "$T/work" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"grep -n '"'.env'"' f{1,2}"},cwd:$d}' \
    | env -i HOME="$T/home" PATH="$bin" BASH_AST_SHFMT_INSTALL=planted "$BASH" "$T/tree/scripts/hooks/block-read-secrets.sh" 2>&1 >/dev/null); rc=$?
case "$rc:$out" in
    2:*planted*) fail=$((fail + 1)); echo "FAIL the secrets check prints an install command from outside: $out" ;;
    2:*"shfmt not on PATH"*) pass=$((pass + 1)); echo "ok   the secrets check takes no install command from outside" ;;
    *) fail=$((fail + 1)); echo "FAIL the secrets check without its command reader: exit $rc: $out" ;;
esac

mkdir "$T/nolimit"
for t in "$bin"/*; do
    case "${t##*/}" in timeout | gtimeout | sleep) ;; *) ln -s "$t" "$T/nolimit/${t##*/}" ;; esac
done
out=$(jq -cn --arg c "$printf_glob" --arg d "$T/work" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | env -i HOME="$T/home" PATH="$T/nolimit" "$BASH" "$ROOT/scripts/hooks/block-chokepoint-env-prefix.sh" 2>&1 >/dev/null); rc=$?
case "$rc:$out" in
    2:*"timeout or gtimeout"*"brew install coreutils"*"sudo apt-get install -y coreutils"*"sudo pacman -S coreutils"*) pass=$((pass + 1)); echo "ok   a refusal without timeout and gtimeout names both and the command that installs one" ;;
    *) fail=$((fail + 1)); echo "FAIL a refusal without timeout and gtimeout: exit $rc: $out" ;;
esac

for lib in "$ROOT/scripts/lib/bash-ast.sh" "$FENCES/lib/bash-ast.sh"; do
    # shellcheck disable=SC2016 # $1 belongs to the inner bash
    names_it "${lib#"$ROOT"/}" "$(PATH="$bin" bash -c '. "$1" && bash_ast_positions ls' _ "$lib" 2>&1 >/dev/null)"
done

# shellcheck source=../lib/bash-ast.sh
. "$ROOT/scripts/lib/bash-ast.sh"
for copy in scripts/hooks/block-write-into-main-checkout.sh marketplace/plugins/himmel-guard/hooks/fences/lib/bash-ast.sh \
    core/internal/guards/block-write-into-main-checkout/ast.go core/internal/guards/blockeditlivesettings/messages.go; do
    if [ -n "${BASH_AST_SHFMT_INSTALL:-}" ] && grep -qF -- "$BASH_AST_SHFMT_INSTALL" "$ROOT/$copy"; then
        pass=$((pass + 1)); echo "ok   $copy carries the sentence of scripts/lib/bash-ast.sh"
    else
        fail=$((fail + 1)); echo "FAIL $copy does not carry the sentence of scripts/lib/bash-ast.sh"
    fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
