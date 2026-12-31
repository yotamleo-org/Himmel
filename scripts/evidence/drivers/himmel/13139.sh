#!/usr/bin/env bash
# evidence: with shard sc1 retired, a running thread titled for sc1-east, registered on a `subchief:` line but with no shard bullet yet, no longer clears sc1's succession duty in chief-duty-sweep.sh, while the same thread still clears sc1-east's own duty and a thread titled for sc1 still clears sc1
# verify: fix
# mutate: scripts/handover/chief-kit/chief-duty-sweep.sh::shard_ids="$shard_ids"$
# not-shown: a live T3 thread list; a stub prints the JSON scripts/t3/thread-list.sh would (https://github.com/pingdotgg/t3code)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail " no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13139.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bucket" "$w/state" "$w/go" "$w/mirror"
doc="$w/bucket/chief.md"
printf '{"schema":1,"workers":[]}\n' > "$w/fleet.json"
printf '[]\n' > "$w/prs.json"
printf '[]\n' > "$w/runs.json"
printf '# source mirror_age_min=1\n' > "$w/dispositions.txt"
printf '# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\n' > "$w/notes.txt"
printf 'handoff\n' > "$w/handoff.md"
printf '#!/usr/bin/env bash\ncat "%s/threads.json"\n' "$w" > "$w/t3-list"
printf '#!/usr/bin/env bash\nexit 99\n' > "$w/gh"
printf '#!/usr/bin/env bash\necho trust\n' > "$w/delta"
chmod +x "$w/t3-list" "$w/gh" "$w/delta"

export HOME="$w" USER_SLUG=u HIMMEL_GUARD_REFUSALS_LOG="$w/refusals.jsonl" TICK_STATE_DIR="$w/state"
export CHIEF_DUTY_SWEEP_PRS="$w/prs.json" CHIEF_DUTY_SWEEP_RUNS="$w/runs.json" CHIEF_DUTY_SWEEP_GO_ROOT="$w/go"
export CHIEF_DUTY_SWEEP_MIRROR="$w/mirror" CHIEF_DUTY_SWEEP_DISPOSITIONS="$w/dispositions.txt"
export CHIEF_DUTY_SWEEP_RESUME_NOTES="$w/notes.txt" CHIEF_DUTY_SWEEP_GH="$w/gh" CHIEF_DUTY_SWEEP_DELTA="$w/delta"
export CHIEF_DUTY_SWEEP_T3_LIST="$w/t3-list" CANCEL_RUNS_PACE_STATE="$w/pace"

chief() {
    {
        printf '# chief\n\n## Live state\n\nsubchief: sc1-east slots=3 doc=%s/sc1-east.md\n\n' "$w"
        printf '## Results (newest at the bottom)\n- 10:30 SUBCHIEF-RETIRING shard=%s handoff=%s/handoff.md\n' "$1" "$w"
    } > "$doc"
}
threads() {
    local t sep=""
    {
        printf '{"threads":['
        for t in "$@"; do
            printf '%s{"threadId":"t-%s","title":"%s","state":"running","createdAt":"2099-01-01T00:00:00.000Z"}' "$sep" "$t" "$t"
            sep=,
        done
        printf '],"owned":[]}\n'
    } > "$w/threads.json"
}
bad=""
step() {
    local got
    bash scripts/handover/chief-kit/chief-duty-sweep.sh --doc "$doc" --workers-from "$w/fleet.json" --bucket "$w/bucket" > "$w/out" 2> "$w/err"
    got="$(grep -c "^DUTY shard-succession-owed $2 " "$w/out")"
    echo "$1: $got succession row(s) for $2, wanted $3"
    [ "$got" = "$3" ] || bad="$bad $4"
    ! grep -Eq '^DUTY\? (shard|subchief)' "$w/out" || bad="$bad unread-input"
}

chief sc1
threads
step "1. sc1 retired, no thread running" sc1 1 no-duty-at-all
threads chief-sc1-east-subchief
step "2. sc1 retired, only the registered sc1-east runs" sc1 1 sc1-cleared-by-sc1-east
threads chief-sc1-subchief chief-sc1-east-subchief
step "3. sc1 retired, its own successor runs beside sc1-east" sc1 0 sc1-successor-ignored
chief sc1-east
threads chief-sc1-east-subchief
step "4. sc1-east retired, its own successor runs" sc1-east 0 sc1-east-excluded-itself

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
