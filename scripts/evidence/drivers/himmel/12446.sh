#!/usr/bin/env bash
# evidence: block-edit-live-settings gives the wanted answer in eight cases with a home, a config folder and a checkout that the script makes; two of them, writes to a plain file, are allowed
# verify: fix
# mutate: scripts/hooks/block-edit-live-settings.sh::_fence_match "$AGY_DIRS" "$wp" under && return 1
# not-shown: a live Claude Code session (https://code.claude.com/docs/en/hooks); macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
hook="$PWD/scripts/hooks/block-edit-live-settings.sh"
[ -r "$hook" ] || setup "no hook"

base="$(unset TMPDIR && . scripts/lib/prim.sh && tmpdir)" || setup "no scratch dir"
trap 'rm -rf "$base"' EXIT
base="$(cd -P "$base" && pwd -P)" || setup "cannot resolve the scratch dir"
work="$base/work"
home="$base/home"
away="$base/away"
mkdir -p "$home/.gemini/config" "$home/.t3/userdata" "$home/himmel_tmp/n1" "$away" "$base/cfg/sessions" "$base/out" "$base/repo/scripts/harnesses" || setup "cannot build fixtures"
printf '{}\n' > "$home/.t3/userdata/settings.json" || setup "cannot build fixtures"
cp -R scripts/hooks scripts/lib "$base/repo/scripts/" || setup "cannot copy the hook"
git init -q "$work" || setup "cannot make the working checkout"

run() {
    local h="$1" home_dir="$2" cfg="$3" cmd="$4"
    jq -n --arg cmd "$cmd" --arg cwd "$work" '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | HOME="$home_dir" CLAUDE_CONFIG_DIR="$cfg" bash "$h" >/dev/null 2>&1
}
bad=0
check() {
    local want="$1" label="$2" got
    shift 2
    run "$@"
    got=$?
    if [ "$got" = "$want" ]; then
        echo "   ok       $label"
    else
        echo "   differs  $label"
        bad=1
    fi
}

nl=$'\n'
py() { printf "python3 - <<'EOF'\n%s\nEOF" "$1"; }
gem="open('$home/.gemini/config/hooks.json','w').write('x')"
plain="$(py "open('$base/out/x.txt','w').write('x')")"
copy="$base/repo/scripts/hooks/block-edit-live-settings.sh"

echo "cases 1 and 2, a write to a plain file: the wanted answer is 0"
check 0 "case 1" "$hook" "$home" "" "$plain"
check 0 "case 2" "$copy" "$away" "" "$plain"

echo "cases 3 to 8: the wanted answer is 2"
check 2 "case 3" "$hook" "$home" "" "$(py "$gem")"
check 2 "case 4" "$hook" "$home" "" "cd $home/himmel_tmp/n1 && python3 - <<'EOF'${nl}$gem${nl}EOF"
check 2 "case 5" "$hook" "$home" "" "$(py "open('$home/.gemini/config/hooks.json','a').write('x')")"
check 2 "case 6" "$hook" "$home" "" "$(py "open('$home/.t3/userdata/settings.json','w').write('x')")"
check 2 "case 7" "$hook" "$away" "$base/cfg" "$(py "open('$base/cfg/sessions/a.json','w').write('x')")"
check 2 "case 8" "$copy" "$away" "" "$(py "open('$base/repo/scripts/harnesses/a.json','w').write('x')")"

[ "$bad" = 0 ] || fail "an answer differs from the wanted one (cases above)"
echo "EVIDENCE-CLAIM holds"
