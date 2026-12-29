#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
SCRIPT="${RED_MAIN_SH:-$HERE/red-main.sh}"
W="$(mktemp -d "${TMPDIR:-/tmp}/red-main.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; printf '%s\n' "${out:-}" >&2; fails=$((fails + 1)); }
has() { if grep -Fq -- "$2" <<< "$out"; then ok "$1"; else bad "$1"; fi; }
hasnt() { if grep -Fq -- "$2" <<< "$out"; then bad "$1"; else ok "$1"; fi; }

mkdir -p "$W/bin" "$W/gh" "$W/cp"
cat > "$W/bin/gh" <<'SH'
#!/usr/bin/env bash
url="" q="."
while [ "$#" -gt 0 ]; do
    case "$1" in api|--paginate|--allow-escape-sequences) ;; --jq) q="$2"; shift ;; *) url="$1" ;; esac
    shift
done
f="$GH_STAND/$(printf '%s' "${url#repos/o/r/}" | tr '/?&=.' '_____')"
[ -f "$f" ] || exit 1
case "$url" in */logs) cat "$f" ;; *) jq -r "$q" "$f" ;; esac
SH
cat > "$W/bin/threads" <<'SH'
#!/usr/bin/env bash
cat "$GH_STAND/threads"
SH
chmod +x "$W/bin/gh" "$W/bin/threads"
export GH_STAND="$W/gh" PATH="$W/bin:$PATH" CP_STATE_DIR="$W/cp" RED_MAIN_REPO=o/r CHIEF_TARGET_THREAD_LIST="$W/bin/threads"

SHA=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
FIX=3333333333333333333333333333333333333333
threads() { printf '{"threads":[%s]}\n' "$1" > "$W/gh/threads"; }
t() { printf '{"threadId":"%s","state":"%s"}' "$1" "$2"; }
chief() { printf '{"v":1,"chiefs":{"c":{"nwo":"O/R","mode":"t3","state":"%s","primary":true,"threadId":"chief-1"}}}\n' "$1" > "$W/cp/chief-target.json"; }
run() {
    local id="$1" sha="$2" n=0 jobs="" j
    shift 2
    printf '{"repository":{"full_name":"o/r"},"head_repository":{"full_name":"o/r"},"head_branch":"main","event":"push","path":".github/workflows/ci.yml","run_attempt":1,"conclusion":"failure","head_sha":"%s"}\n' "$sha" > "$W/gh/actions_runs_$id"
    for j in "$@"; do
        n=$((n + 1))
        jobs="$jobs${jobs:+,}{\"conclusion\":\"failure\",\"name\":\"$j\",\"id\":$id$n}"
    done
    printf '{"jobs":[%s]}\n' "$jobs" > "$W/gh/actions_runs_${id}_attempts_1_jobs_per_page_100"
}
red() { out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
fresh() { rm -f "$W/cp/red-main.json"; chief active; threads "$(t chief-1 running)"; }
state() { jq -r "$1" "$W/cp/red-main.json"; }
orders() { grep -c '^ORDER delegate' <<< "$out"; }

fresh
red event 'x1; rm'
if [ "$rc" = 2 ] && [ ! -f "$W/cp/red-main.json" ]; then ok "a run id that is no number is refused"; else bad "a run id that is no number is refused"; fi
run 10 $SHA lint
sed -i.bak 's/"head_branch":"main"/"head_branch":"topic"/' "$W/gh/actions_runs_10"
red event 10
if [ "$rc" = 2 ] && [ ! -f "$W/cp/red-main.json" ]; then ok "a run that is not main's is refused"; else bad "a run that is not main's is refused"; fi

fresh
run 11 $SHA lint "shell-unit-shard (ubuntu-latest, 2)" "shell-unit (ubuntu-latest)"
printf '2026-01-01T00:00:00Z [FAIL] scripts/x/test-a.sh (rc=1, 3s)\n' > "$W/gh/actions_jobs_112_logs"
red event 11 --self disp-1
has "a red run starts a worker for a failing job" "- lint"
has "a failing suite is named from the shard log" "- scripts/x/test-a.sh"
hasnt "the aggregate job is no problem of its own" "- shell-unit (ubuntu-latest)"
has "the brief carries a retask block" "RETASK CHANNEL:"
has "the brief names the dispatcher to wake" "send thread disp-1"
if [ "$(orders)" = 2 ]; then ok "two problems, two workers"; else bad "two problems, two workers"; fi

red started p1 w-1
red started p2 w-2
threads "$(t chief-1 running),$(t w-1 running),$(t w-2 running)"
run 12 $SHA2 lint
red event 12
has "a repeated red goes to the worker who has it" "ORDER send w-"
hasnt "a repeated red starts no second worker" "ORDER delegate"
red event 12
hasnt "a replayed delivery sends nothing" "ORDER send"

fresh
run 21 $SHA lint ci-gate bun-suites-result "bun-suites (1)"
red event 21
hasnt "the gate job is no problem beside a red one" "- ci-gate"
hasnt "a result job is no problem beside its red jobs" "- bun-suites-result"
has "the job behind it is" "- bun-suites (1)"

fresh
run 13 $SHA a b c d e
red event 13
if [ "$(orders)" = 1 ] && [ "$(state '.problems[0].checks | length')" = 5 ]; then
    ok "more than three checks at one commit are one problem"
else bad "more than three checks at one commit are one problem"; fi

fresh
run 14 $SHA a b c
red event 14
run 15 $SHA2 d
red event 15
hasnt "a fourth problem waits" "ORDER delegate"
red started p1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
red "done" p1 merged $FIX "a repaired"
has "the end line goes to the chief" "ORDER chief chief-1"
has "done says that problems wait" "problems wait"
red next
has "the freed slot starts the waiting one" "- d"
printf '{"status":"ahead"}\n' > "$W/gh/compare_${SHA}___$FIX"
run 16 $SHA a
red event 16
has "a run from before the repair is ignored" "lacks the merged repair"
hasnt "and starts nothing" "ORDER delegate"

fresh
chief retired
run 17 $SHA lint
red event 17
hasnt "no active chief: no worker starts" "ORDER delegate"
has "and says so" "no active chief"
red line "kept"
has "a line waits without a chief" "1 line(s) wait"
chief active
red next
has "the kept line is sent once a chief is there" "ORDER chief chief-1"
has "and the problem starts" "ORDER delegate p1"

fresh
run 18 $SHA lint
red event 18
red started p1 w-1
threads "$(t chief-1 running),$(t w-1 settled)"
red next
has "a worker that is gone frees its slot and is reported" "ended without a report"

fresh
chief retired
run 19 $SHA lint
red event 19
printf '{"workflow_runs":[{"id":20,"event":"push","conclusion":"success"}]}\n' > "$W/gh/actions_workflows_ci_yml_runs_branch_main_status_completed_per_page_20"
printf '{"jobs":[{"conclusion":"success","name":"lint","id":1}]}\n' > "$W/gh/actions_runs_20_jobs_per_page_100"
chief active
red next
has "a waiting problem that passed on a newer run is dropped" "passed on a newer run"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed." >&2; exit 1; }
echo "all cases passed"
