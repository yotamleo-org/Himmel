#!/usr/bin/env bash
# evidence: a judge's lone quoted `cat > <judge scratch>.md <<'EOF'` heredoc citing go.sh, merge-on-green.sh and HIMMEL_CONSOLE_LEG passes both Bash text guards, while chained, unquoted, out-of-root and real chokepoint calls stay denied, and the judge agent's new Write reaches only its judge dir.
# verify: fix
# mutate: scripts/lib/judge-heredoc.sh::[ "$under" = 1 ] || return 1
# not-shown: a live Claude Code session; each hook reads the PreToolUse payload the harness would send (https://code.claude.com/docs/en/hooks)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
H=scripts/hooks
T=$(mktemp -d "${TMPDIR:?}/ev13150.XXXXXX") || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
T=$(cd -P "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
U=$(id -u)
export HIMMEL_TMP_ROOT="$T/disk"
mkdir -m 700 "$T/disk" "$T/disk/claude-$U" "$T/disk/claude-$U/j13150"
JD="$T/disk/claude-$U/j13150"
printf 'ev13150\n' > "$JD/.holder"
LEG=$(. scripts/lib/himmel-tmp.sh && himmel_judge_scratch_legacy_root "$U") || exit 2
[ -d "$LEG" ] || mkdir -m 700 "$LEG"
LJ=$(mktemp -d "$LEG/j13150.XXXXXX") || exit 2 # prim-ok: the legacy judge root is a fixed path the guards read
NL=$'\n'
D=scripts/handover
MOG=$D/merge-on-green.sh
BODY="Checked scripts/handover/chief-kit/go.sh:40 and scripts/cr/review-round.sh:2929.${NL}go.sh refuses under HIMMEL_CONSOLE_LEG; HIMMEL_CONSOLE_LEG=1 bash $MOG is the chief's.${NL}arm-resume.sh is untouched."
bad=0

# shellcheck disable=SC2329
bash_rc() {
    jq -cn --arg c "$2" --arg d "$PWD" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' \
        | env -u HIMMEL_REPO -u ENV_PREFIX_GUARD_OK bash "$H/$1.sh" >/dev/null 2>&1
}
# shellcheck disable=SC2329
write_rc() {
    jq -cn --arg a "$2" --arg p "$3" '{hook_event_name:"PreToolUse",tool_name:"Write",agent_type:$a,agent_id:"aev1",tool_input:{file_path:$p,content:"x"}}' \
        | env -u JUDGE_WRITE_SCOPE_OK bash "$H/$1.sh" >/dev/null 2>&1
}
want() {
    local w=$1 label=$2 rc
    shift 2
    "$@"
    rc=$?
    if [ "$rc" = "$w" ]; then
        echo "ok   rc=$rc  $label"
    else
        echo "BAD  rc=$rc (want $w)  $label"
        bad=1
    fi
}

echo "--- the evidence heredoc passes both text guards"
for g in guard-pr-check-literal block-chokepoint-env-prefix; do
    want 0 "$g: heredoc under the judge scratch root" bash_rc "$g" "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
    want 0 "$g: heredoc under the legacy judge scratch root" bash_rc "$g" "cat > $LJ/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
done
echo "--- negative controls stay denied"
for g in guard-pr-check-literal block-chokepoint-env-prefix; do
    want 2 "$g: unquoted <<EOF" bash_rc "$g" "cat > $JD/evidence.md <<EOF${NL}${BODY}${NL}EOF"
    want 2 "$g: chained && bash go.sh" bash_rc "$g" "cat > $JD/evidence.md <<'EOF' && HIMMEL_CONSOLE_LEG=1 bash scripts/handover/chief-kit/go.sh 1 abc${NL}${BODY}${NL}EOF"
    want 2 "$g: chokepoint after the terminator" bash_rc "$g" "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF${NL}HIMMEL_CONSOLE_LEG=1 bash $MOG"
    want 2 "$g: heredoc into a tracked repo file" bash_rc "$g" "cat > $PWD/docs/glossary.md <<'EOF'${NL}${BODY}${NL}EOF"
done
want 2 "block-chokepoint-env-prefix: real HIMMEL_CONSOLE_LEG=1 bash merge-on-green.sh" bash_rc block-chokepoint-env-prefix "HIMMEL_CONSOLE_LEG=1 bash $MOG"
echo "--- the judge agent's Write is fenced to its judge dir"
if grep -qx 'tools: Read, Bash, Write, WebFetch, WebSearch' .claude/agents/judge.md; then echo "ok   judge.md lists Write"; else echo "BAD  judge.md has no Write tool"; bad=1; fi
want 0 "judge Write to <judge dir>/evidence.md" write_rc guard-judge-write-scope judge "$JD/evidence.md"
want 2 "judge Write to a tracked repo file" write_rc guard-judge-write-scope judge "$PWD/.claude/agents/judge.md"
want 2 "judge Write to a tracked hook" write_rc guard-judge-write-scope judge "$PWD/$H/guard-judge-write-scope.sh"

rm -rf "$LJ"
if [ "$bad" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a judge evidence heredoc is refused, a control slipped through, or the judge's Write is unfenced"
exit 1
