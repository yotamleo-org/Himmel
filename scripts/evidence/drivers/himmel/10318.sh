#!/usr/bin/env bash
# evidence: the live-settings guard's agy text helpers strip quotes, parens, backticks and separators with one checked tr each (equal-length sets, a failed tr denies) and no bracket-class substitution (quadratic on bash 3.2), and the guard still denies those payloads.
# not-shown: the bash 3.2.57 wall time of the 400-line heredoc and 3000-word cases (the sandbox hides that binary; the station measured it), every other bracket-class substitution in the hook, and the guard's other allow and deny decisions (test-block-edit-live-settings.sh covers them)
# mutate: scripts/hooks/block-edit-live-settings.sh::s=$(printf '%s' "$s" | LC_ALL=C tr '()`;&|' '\040\040\040\012\012\012') || return 0
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
hook=scripts/hooks/block-edit-live-settings.sh
[ -f "$hook" ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || { echo "setup error: jq missing"; exit 2; }

echo "1. structure of _agy_text_writes and _agy_text_segs"
body() { awk -v fn="$1" '$0 ~ "^" fn "\\(\\) \\{" { on = 1 } on { print } on && /^}/ { exit }' "$hook"; }
bad=''
for fn in _agy_text_writes _agy_text_segs; do
    text="$(body "$fn")"
    [ -n "$text" ] || { echo "setup error: $fn not found in $hook"; exit 2; }
    classes="$(printf '%s\n' "$text" | grep -cE '\$\{[a-z]+//\[' || true)"
    trs="$(printf '%s\n' "$text" | grep -cE '[|] *(LC_ALL=C +)?tr ' || true)"
    unchecked="$(printf '%s\n' "$text" | grep -E '[|] *(LC_ALL=C +)?tr ' | grep -vc '[)] || return 0$' || true)"
    echo "   $fn: bracket-class substitutions=$classes tr passes=$trs unchecked tr passes=$unchecked"
    [ "$classes" = 0 ] || bad="$bad $fn has $classes bracket-class substitution(s);"
    [ "$trs" -ge 1 ] || bad="$bad $fn has no tr pass;"
    [ "$unchecked" = 0 ] || bad="$bad $fn has $unchecked tr pass(es) with no return-on-failure;"
done
map="$(body _agy_text_segs | sed -n "s/.*tr '\([^']*\)' '\([^']*\)'.*/\1 \2/p")"
set1="${map%% *}" set2="${map#* }"
set2="$(printf '%s' "$set2" | sed 's/\\[0-7][0-7][0-7]/./g')"
echo "   _agy_text_segs map: ${#set1} source characters to ${#set2} replacement characters"
[ "${#set1}" -gt 0 ] && [ "${#set1}" = "${#set2}" ] || bad="$bad _agy_text_segs tr sets differ in length (${#set1} vs ${#set2});"

echo "2. the real hook on a heredoc payload (the text path), one row per stripped character"
work="$(mktemp -d "${TMPDIR:?}/ev-10318.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
work="$(cd "$work" && pwd -P)" || fail "no scratch directory"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" || fail "no scratch home"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
if ! { git init -q "$work/primary" && git -C "$work/primary" commit -q --allow-empty -m init \
    && git -C "$work/primary" worktree add -q "$work/wt" -b ev >/dev/null 2>&1; }; then
    echo "setup error: no git fixture"
    exit 2
fi

hook_rc() {
    jq -n --arg c "bash <<'EOF'"$'\n'"$1"$'\n'"EOF" --arg w "$work/wt" \
        '{tool_name: "Bash", tool_input: {command: $c, cwd: $w}}' \
        | HOME="$work/home" bash "$PWD/$hook" >/dev/null 2>&1
    echo "$?"
}
verb="agy mcp add srv -- cmd"
row() {
    local label="$1" want="$2" got
    got="$(hook_rc "$3")"
    echo "   $label: rc=$got (want $want)"
    [ "$got" = "$want" ] || bad="$bad $label rc=$got want $want;"
}
row "plain" 2 "$verb"
row "double-quoted words" 2 "\"agy\" \"mcp\" add srv -- cmd"
row "single-quoted words" 2 "'agy' 'mcp' add srv -- cmd"
row "open paren" 2 "($verb"
row "close paren" 2 "(true)$verb"
row "backtick" 2 "echo \`$verb\`"
row "semicolon" 2 "true;$verb"
row "ampersand" 2 "true&$verb"
row "pipe" 2 "true|$verb"
row "benign control" 0 "echo ok (a) \`b\` \"c\" 'd'"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:${bad%;}"
exit 1
