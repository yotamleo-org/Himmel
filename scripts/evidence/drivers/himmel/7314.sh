#!/usr/bin/env bash
# evidence: a red scheduled run of every workflow but those workflow-red-list.txt names as not listed gets a ci-red issue from workflow-red-issue.sh.
# not-shown: GitHub itself, stood in for by a gh stub; the workflow_run trigger, which the workflow suite compares with the list; a planted fault, which is not possible because the change is a list and a workflow.
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w=$(mktemp -d "${TMPDIR:-.}/red.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || fail "cannot make folders"

cat > "$w/bin/gh" <<'SH' || fail "cannot write the gh stub"
#!/usr/bin/env bash
case "$1 $2" in
  "api repos/o/r/actions/runs/900") printf '%s\tschedule\tmain\tabc\tfailure\tU\n' "$NAME" ;;
  "issue create") echo opened >> "$OPENED" ;;
esac
SH
chmod +x "$w/bin/gh" || fail "cannot start the gh stub"

not_listed() {
    local l
    while IFS= read -r l; do
        case "$l" in "# not-listed: $1 -- "*) return 0 ;; esac
    done < scripts/ci/workflow-red-list.txt
    return 1
}

silent="" n=0
for f in .github/workflows/*.yml .github/workflows/*.yaml; do
    [ -f "$f" ] || continue
    grep -Eq '^[[:space:]]*-[[:space:]]*cron:' "$f" || continue
    name=$(sed -n 's/^name:[[:space:]]*//p' "$f" | head -n 1)
    name=${name#\"} name=${name%\"}
    ! not_listed "$name" || continue
    n=$((n + 1))
    rm -f "$w/opened"
    said=$(PATH="$w/bin:$PATH" NAME="$name" OPENED="$w/opened" GITHUB_REPOSITORY=o/r bash scripts/ci/workflow-red-issue.sh 900 2>&1)
    if [ -s "$w/opened" ]; then echo "   $name: issue opened"; else echo "   $name: nobody told (${said##*workflow-red-issue: })"; silent="$silent $name"; fi
done
[ "$n" -gt 0 ] || fail "no scheduled workflow found"
[ -z "$silent" ] || fail "some red runs tell nobody"
echo "EVIDENCE-CLAIM holds"
