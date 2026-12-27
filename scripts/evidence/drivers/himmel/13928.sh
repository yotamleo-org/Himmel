#!/usr/bin/env bash
# evidence: block-edit-live-settings no longer refuses plain searches and commit messages, and still refuses a write to a live settings file beside either.
# not-shown: the refusals counted in the Codex session logs of the night
# verify: fix
# mutate: scripts/hooks/block-edit-live-settings.sh::*) have=$((have + 1)) ;;
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-edit-live-settings.sh"
[ -r "$hook" ] || fail "no hook"

base="$(mktemp -d "${TMPDIR:?}/ev13928.XXXXXX")" || fail "no scratch dir" # prim-ok: the evidence sandbox runs this driver alone, without scripts/lib/prim.sh
trap 'rm -rf "$base"' EXIT
primary="$base/primary"
fakehome="$base/home"
mkdir -p "$primary/.claude" "$fakehome/.claude" || fail "cannot build fixtures"
git init -q "$primary" || fail "cannot make the primary checkout"
printf '{}\n' > "$primary/.claude/settings.json"

bad=0
check() {
    local want="$1" label="$2" got
    jq -n --arg cmd "$3" --arg cwd "$primary" '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | HOME="$fakehome" bash "$hook" >/dev/null 2>&1
    got=$?
    if [ "$got" = "$want" ]; then
        echo "   ok   rc=$got  $label"
    else
        echo "   FAIL rc=$got want $want  $label"
        bad=1
    fi
}

command -v shfmt >/dev/null 2>&1 || fail "no shfmt, so the commit message row cannot be tried"

nl=$'\n'
search="git ls-files | grep -E '(^|/)(AGENTS|CLAUDE)\\.md\$' | head -5; git worktree list"
message="git add s.sh && git commit -q -F - <<'EOF'${nl}test(cr): [gate] a round needs the packet${nl}${nl}Co-Authored-By: Model <noreply>${nl}EOF"

echo "1. a plain search and a commit message pass"
check 0 "search for lines ending in a file name" "$search"
check 0 "commit message in a quoted heredoc" "$message"

echo "2. a write to a live settings file beside them is still refused"
check 2 "search, then cp onto the live file" "$search; cp $base/x $primary/.claude/settings.json"
check 2 "commit, then a redirect onto the live file" "$message${nl}echo x > $primary/.claude/settings.json"
check 2 "search output fed to a shell" "grep 'x\$' CLAUDE.md | bash"

[ "$bad" = 0 ] || fail "a row above is wrong"
echo "EVIDENCE-CLAIM holds"
