#!/usr/bin/env bash
# evidence: with a made-up verdict folder and a stub in place of gh, the real writer signs two branch GOs of one judge at one head and then ties the newest one to the pull request; with a NO-GO of that judge beside them it ties nothing
# verify: fix
# not-shown: a live pull request and the gate that reads the bound paper at a merge
# mutate: scripts/handover/chief-kit/write-verdict.sh::bno=${bf##*/}
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/handover/chief-kit/write-verdict.sh ] || fail "no verdict writer at this ref"

w="$(mktemp -d "${TMPDIR:?}/bind-newest.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
e=""
trap 'rm -rf "$w" "$e"' EXIT
export HOME="$w/home"
{ mkdir "$w/tool" && cp -R scripts "$w/tool/" && git init -q "$w/tool"; } || fail "no scratch repository"
writer="$w/tool/scripts/handover/chief-kit/write-verdict.sh"
# shellcheck source=scripts/lib/himmel-tmp.sh disable=SC1091
. "$PWD/scripts/lib/himmel-tmp.sh" || fail "no scratch helper"
s="$(himmel_judge_scratch_root)" || s="$(himmel_judge_scratch_legacy_root)" || fail "no session scratch root"
{ mkdir -p "$s" && chmod 700 "$s"; } || fail "no session scratch folder"
e="$(mktemp -d "$s/bind-newest.XXXXXX")" || fail "no evidence folder" # prim-ok: the writer takes its evidence file from there only
export USER_SLUG="tuser"
export HANDOVER_DIR="$w/root"
export HIMMEL_VERDICT_MODEL="claude-opus-5-5"
export HIMMEL_VERDICT_EFFORT="high"
export HIMMEL_CEILINGS_LEDGER="$w/ceilings.tsv"
export CLAUDE_CODE_SESSION_ID="sess-bind"
unset HIMMEL_BUCKET_DIR HIMMEL_REPO HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_JUDGE_QID HIMMEL_CONSOLE_RELAY
mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$w/bin" || fail "no scratch folders"
printf '%064d\n' 7 >"$HOME/.config/himmel/go-hmac.key"
head="$(printf '%040d' 1)"
cat >"$w/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$*" in
    "pr view 7 "*) printf '{"state":"OPEN","headRefOid":"%040d","headRefName":"fix/x","baseRefName":"main","isCrossRepository":false}\n' 1 ;;
    *) exit 1 ;;
esac
SH
chmod +x "$w/bin/gh" || fail "no stub"
export PATH="$w/bin:$PATH"
printf 'class: option-parsing\n\n## Evidence checked\n\n- 1. read the change\n' >"$e/evidence.md"

say() {
    local out rc
    out="$(bash "$writer" "$@" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep '^write-verdict:'
    return "$rc"
}
sign() { say "$1" "$2" "$head" --judge "$3" --branch fix/x --evidence-file "$e/evidence.md"; }
tie() { say "$1" GO "$head" --bind --pr 7; }
bound() { find "$HANDOVER_DIR" -name "bind-pr7-$head.md" -path "*/$1/*"; }

echo "1. one judge signs a GO, then signs a second GO for the same head"
sign twice GO judge || fail "the first GO was not signed"
sleep 2
sign twice GO judge-2 || fail "the second GO was not signed"
echo "2. tie the approval to pull request 7"
tie twice
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "two signed GOs of one judge blocked the pull request"
f="$(bound twice)"
[ -n "$f" ] || fail "no bound record"
grep '^bound-from: ' "$f"
grep -qx 'bound-from: twice/judge-2.md' "$f" || fail "the older paper was tied"

echo "3. the same, with a NO-GO of that judge beside the two GOs"
sign veto GO judge || fail "the first GO was not signed"
sleep 2
sign veto GO judge-2 || fail "the second GO was not signed"
sleep 2
sign veto NO-GO judge-3 || fail "the NO-GO was not signed"
tie veto
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "with a NO-GO of that judge the writer did not refuse with exit 2"
left="$(bound veto)" || fail "the search for a bound record failed"
[ -z "$left" ] || fail "a bound record was written beside a NO-GO"

echo "EVIDENCE-CLAIM holds"
