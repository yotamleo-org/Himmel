#!/usr/bin/env bash
# evidence: go.sh writes no merge GO by hand while a hold label or a merge-hold line stands, while a judge sent out for the head has no verdict, or when --contract contradicts the PR text (exit 13), and still writes the GO once the text is clean, no hold stands and the judge has answered.
# not-shown: the live Jira and GitHub reads, for which fixed stubs stand in; a judge started as a T3 thread, which writes no marker (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/handover/chief-kit/go.sh::_go_contract_ok "$CONTRACT"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree; } || fail "cannot make a throwaway repo"

export KP=ACME
export HIMMEL_TMP_ROOT="${TMPDIR:?}/himmel_tmp"
# shellcheck disable=SC1091
. scripts/handover/chief-kit/testlib-go.sh >/dev/null || fail "cannot load the go.sh test fixture"
set +e
unset HIMMEL_BUS_NAME

R="$GO_TMP/evidence-root"
DOC="$GO_TMP/chief.md"
mkdir -p "$R/$VSCOPE/judge-pending"
printf '# chief\n\n## Live state\n- merge-hold: 77\n\n## Results\n' > "$DOC"
LEFT='## Ticket coverage\n- ask: done\n\nRemaining: slice 2\n\nRED then GREEN: the new row failed before the change\n'
bad=""
row() {
    local want="$1" name="$2" r=0 got
    shift 2
    env "$@" HANDOVER_DIR="$R" bash "$SCRIPT" --no-deliver ${HOLD_DOC:+--doc "$HOLD_DOC"} --contract yes 77 "$SHA" >/dev/null 2>&1 || r=$?
    got="exit $r, $([ -e "$R/.locks/go/77.$SHA" ] && echo 'GO written' || echo 'no GO')"
    echo "$name: $got"
    [ "$got" = "$want" ] || bad="$bad [$name]"
    rm -rf "$R/.locks"
}
NO='exit 13, no GO'
YES='exit 0, GO written'

row "$YES" "1. clean text, no hold, no judge" A=1
row "$NO" "2. --contract yes and the text says Remaining: slice 2" READY_STUB_BODY="$LEFT"
row "$NO" "3. the ticket carries the label held" READY_STUB_LABELS=held
HOLD_DOC="$DOC" row "$NO" "4. the chief doc says merge-hold: 77" A=1
printf 'qid: qa\npr: 77\nhead: %s\ndispatched-at: 2026-12-01T10:00:00Z\ndispatched-epoch: 1796119200\nspec: /x/spec-qa.json\n' "$SHA" > "$R/$VSCOPE/judge-pending/77.$SHA.qa"
row "$NO" "5. judge qa was sent out and has no verdict" A=1
VPR=77 VWRITTEN=2026-12-01T10:05:00Z verdict "$R" qa "**GO** for head \`$SHA\`."
row "$YES" "6. judge qa answered GO" A=1

[ -z "$bad" ] || fail "not as claimed:$bad"
echo "EVIDENCE-CLAIM holds"
