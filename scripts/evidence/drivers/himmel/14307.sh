#!/usr/bin/env bash
# evidence: block-edit-live-settings lets a note saved with cat or tee through when each target is written out in the command, whatever its text names, and judges every other command as a whole.
# not-shown: the guard's other allow and deny decisions (test-block-edit-live-settings.sh covers them) and the Go twin's answers (its recorded cases cover them)
# mutate: scripts/hooks/block-edit-live-settings.sh::and (.prog == "cat" or all(.argv[]; written_out))
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-edit-live-settings.sh"
[ -r "$hook" ] || fail "no hook"
for tool in jq shfmt git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup error: $tool missing"; exit 2; }
done

base="$(mktemp -d "${TMPDIR:?}/ev14307.XXXXXX")" || { echo "setup error: no scratch dir"; exit 2; } # prim-ok: the evidence sandbox runs this driver alone, without scripts/lib/prim.sh
trap 'rm -rf "$base"' EXIT
mkdir -p "$base/primary/.claude" "$base/home/.claude" || { echo "setup error: no fixture"; exit 2; }
git init -q "$base/primary" || { echo "setup error: no git fixture"; exit 2; }
printf '{}\n' > "$base/primary/.claude/settings.json"
printf '{}\n' > "$base/home/.claude/settings.json"

nl=$'\n'
bad=0
check() {
    local want="$1" head="$2" text="${3-see .claude/settings.json}" got
    jq -n --arg cmd "$head$nl$text${nl}EOT" --arg cwd "$base/primary" \
        '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | HOME="$base/home" bash "$hook" >/dev/null 2>&1
    got=$?
    if [ "$got" = "$want" ]; then
        echo "   ok   rc=$got  $head"
    else
        echo "   FAIL rc=$got want $want  $head"
        bad=1
    fi
}

echo "1. each target is written out: the note is plain text"
check 0 "tee /scratch/a.md <<'EOT'"
check 0 "tee -a /scratch/a.md '/scratch/my note.md' <<'EOT'"
check 0 "tee ~/a.md <<'EOT'"
check 0 "cat > /scratch/a.md <<'EOT'"
check 0 "cat <<'EOT' | tee /scratch/a.md"

echo "2. every other command: judged as a whole"
check 2 "tee \"\$F\" <<'EOT'"
check 2 "tee /scratch/a.md \"\$F\" <<'EOT'"
check 2 "tee \"\$(cat /scratch/where)\" <<'EOT'"
check 2 "tee /scratch/a* <<'EOT'"
check 2 "tee /dev/fd/3 <<'EOT'"
check 2 "cat <<'EOT' | tee \"\$F\""
check 2 "cat > \"\$F\" <<'EOT'"
check 2 "cat > /scratch/a* <<'EOT'"
check 2 "tee .claude/settings.json <<'EOT'"
check 0 "tee \"\$F\" <<'EOT'" "plain words"

[ "$bad" = 0 ] || fail "a note got the wrong answer (rows above)"
echo "EVIDENCE-CLAIM holds"
