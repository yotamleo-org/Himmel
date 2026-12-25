#!/usr/bin/env bash
# evidence: block-edit-live-settings lets a command through that only reads or names a live settings path (ls of it, a tee heredoc to a scratch file whose body names it, a python3 -c filter with a settings string) while every write to a live settings file still denies.
# not-shown: the 14-day refusal counts (1,223 refusals, 59% naming no settings path) from the operator's hook-runs log
# mutate: scripts/hooks/block-edit-live-settings.sh::and all(.[]; ((.prog == "cat" and .argv[0].raw == "cat") or (.prog == "tee" and .argv[0].raw == "tee")) and .opaque == null
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-edit-live-settings.sh"
[ -r "$hook" ] || fail "no hook"

base=""
for _try in 1 2 3 4 5 6 7 8; do
    base="$(mktemp -d "${TMPDIR:?}/ev12997.XXXXXX")" || fail "no scratch dir" # prim-ok: the evidence sandbox runs this driver alone, without scripts/lib/prim.sh
    case "$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')" in
        *tee*) rmdir "$base"; base="" ;;
        *) break ;;
    esac
done
[ -n "$base" ] || fail "no scratch dir name clear of a reserved word"
trap 'rm -rf "$base"' EXIT
primary="$base/primary"
fakehome="$base/home"
mkdir -p "$primary/.claude" "$fakehome/.claude" || fail "cannot build fixtures"
git init -q "$primary" || fail "cannot make the primary checkout"
printf '{}\n' > "$primary/.claude/settings.json"
printf '{}\n' > "$fakehome/.claude/settings.json"

rc_of() {
    jq -n --arg cmd "$1" --arg cwd "$primary" '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | HOME="$fakehome" bash "$hook" >/dev/null 2>&1
    echo "$?"
}

tee_ok=0
command -v shfmt >/dev/null 2>&1 || tee_ok=2

nl=$'\n'
bad=0
check() {
    local want="$1" label="$2" cmd="$3" got
    got="$(rc_of "$cmd")"
    if [ "$got" = "$want" ]; then
        echo "   ok   rc=$got  $label"
    else
        echo "   FAIL rc=$got want $want  $label"
        bad=1
    fi
}

echo "1. reads and data that only name a live settings path allow"
check 0 "ls of a live settings file" "ls -la $primary/.claude/settings.json"
check 0 "ls of a user settings file then git status" "ls $fakehome/.claude/settings.local.json && git status"
check "$tee_ok" "tee heredoc to a scratch file, body names a settings path" "tee $base/scratch.md <<'EOT'${nl}see $primary/.claude/settings.json${nl}EOT"
check "$tee_ok" "tee -a heredoc to a scratch file, body holds a settings string" "tee -a $base/scratch.md <<'EOT'${nl}x = '.claude/settings.json'${nl}EOT"
check 0 "python -c list holding a settings name" "python3 -I -c \"w=['settings.json']; print(w)\""
check 0 "pipe into a python -c filter holding a settings string" "cat $base/prs.json | python3 -I -c \"import sys;w=['.claude/settings.json'];print([p for p in sys.stdin if any(x in p for x in w)])\""
check 0 "grep of a live settings file" "grep -n x $primary/.claude/settings.json"

echo "2. every write to a live settings file still denies"
check 2 "tee heredoc onto a live settings file" "tee $primary/.claude/settings.json <<'EOT'${nl}{}${nl}EOT"
check 2 "tee -a heredoc onto a user settings file" "tee -a $fakehome/.claude/settings.json <<'EOT'${nl}{}${nl}EOT"
check 2 "ls with a redirect onto a live settings file" "ls $primary/.claude/settings.json > $primary/.claude/settings.json"
check 2 "ls then cp onto a live settings file" "ls $primary/.claude/settings.json && cp $base/x $primary/.claude/settings.json"
check 2 "python -c opening a live settings file for write" "python3 -I -c \"w=['$primary/.claude/settings.json'];open(w[0],'w').write('{}')\""
check 2 "echo redirect onto a live settings file" "echo x > $primary/.claude/settings.json"
check 2 "cat heredoc onto a live settings file" "cat > $primary/.claude/settings.json <<'EOT'${nl}{}${nl}EOT"
check 2 "cp onto a live settings file" "cp $base/x $primary/.claude/settings.json"

[ "$bad" = 0 ] || fail "a read allowed or a write denied wrongly (rows above)"
echo "EVIDENCE-CLAIM holds"
