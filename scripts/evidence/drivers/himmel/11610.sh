#!/usr/bin/env bash
# evidence: for a READY worker off the native lane chief-duty-sweep.sh prints the readiness and the go-ahead command with the answer of the worker document, asks for a comparison with the PR text before a yes, and with no answer there it names finding it as the next step
# verify: fix
# mutate: scripts/handover/chief-kit/chief-duty-sweep.sh::qkit=$(q "$kit") ct=$(doc_contract "$ldoc")
# not-shown: ready-check.sh and go.sh accepting the printed line, which need a real pull request (https://docs.github.com/en/rest/pulls/pulls)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail " no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-11610.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bucket" "$w/state" "$w/go/.locks/go" "$w/mirror"
KP=HIMMEL
chief="$w/bucket/chief.md"
doc="$w/bucket/$KP-9100-N1.md"
head=1111111111111111111111111111111111111111
printf '# chief\n' > "$chief"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"t3"}]}\n' "$doc" > "$w/fleet.json"
printf '[{"number":101,"headRefName":"feat/thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$head" > "$w/prs.json"
printf '[]\n' > "$w/runs.json"
printf '# source mirror_age_min=1\n' > "$w/dispositions.txt"
printf '# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\n' > "$w/notes.txt"
printf '#!/usr/bin/env bash\necho "{\\"threads\\":[],\\"owned\\":[]}"\n' > "$w/t3-list"
printf '#!/usr/bin/env bash\nexit 99\n' > "$w/gh"
printf '#!/usr/bin/env bash\necho trust\n' > "$w/delta"
chmod +x "$w/t3-list" "$w/gh" "$w/delta"

export HOME="$w" USER_SLUG=u HIMMEL_GUARD_REFUSALS_LOG="$w/refusals.jsonl" TICK_STATE_DIR="$w/state"
export CHIEF_DUTY_SWEEP_PRS="$w/prs.json" CHIEF_DUTY_SWEEP_RUNS="$w/runs.json" CHIEF_DUTY_SWEEP_GO_ROOT="$w/go"
export CHIEF_DUTY_SWEEP_MIRROR="$w/mirror" CHIEF_DUTY_SWEEP_DISPOSITIONS="$w/dispositions.txt"
export CHIEF_DUTY_SWEEP_RESUME_NOTES="$w/notes.txt" CHIEF_DUTY_SWEEP_GH="$w/gh" CHIEF_DUTY_SWEEP_DELTA="$w/delta"
export CHIEF_DUTY_SWEEP_T3_LIST="$w/t3-list" CANCEL_RUNS_PACE_STATE="$w/pace"

bad=""
step() {
    local line
    printf '# worker\n\n%s\n\n## Results (newest at the bottom)\n- 10:05 READY 101 %s GREEN\n' "$1" "$head" > "$doc"
    bash scripts/handover/chief-kit/chief-duty-sweep.sh --doc "$chief" --workers-from "$w/fleet.json" --bucket "$w/bucket" > "$w/out" 2> "$w/err"
    line="$(grep '^DUTY go-owed 101@' "$w/out" | sed "s#[^ ]*/scripts/handover/chief-kit/##g; s#$w#W#g")"
    echo "document says [$1]"
    printf '  %s\n' "$line" | sed "s#W/bucket/$KP-9100-N1\.md#DOC#g; s#[^ ]*/scripts/handover/chief-kit#KIT#g"
    shift
    for want in "$@"; do
        case "$line" in *"$want"*) ;; *) echo "  missing: $want"; bad="$bad missing" ;; esac
    done
}
step '> **Completes ticket:** yes' "next: first compare with the PR text" "ready-check.sh --contract yes 101 $head," "go.sh --contract yes 101 $head "
step '> **Completes ticket:** no' "ready-check.sh --contract no 101 $head," "go.sh --contract no 101 $head "
step '' "next: find the answer: does PR 101 finish its ticket?"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
