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
LIST="$W/cp/red-episodes.tsv"
threads() { printf '{"threads":[%s]}\n' "$1" > "$W/gh/threads"; }
t() { printf '{"threadId":"%s","state":"%s"}' "$1" "$2"; }
chief() { printf '{"v":1,"chiefs":{"c":{"nwo":"O/R","mode":"t3","state":"%s","primary":true,"threadId":"chief-1"}}}\n' "$1" > "$W/cp/chief-target.json"; }
green() { printf '{"workflow_runs":[%s]}\n' "${1:+{\"id\":$1,\"event\":\"push\",\"conclusion\":\"success\"\}}" > "$W/gh/actions_workflows_ci_yml_runs_branch_main_status_completed_per_page_20"; }
run() {
    local id="$1" n=0 jobs="" j
    shift
    printf '{"repository":{"full_name":"o/r"},"head_repository":{"full_name":"o/r"},"head_branch":"main","event":"push","path":".github/workflows/ci.yml","run_attempt":1,"conclusion":"failure","head_sha":"%s"}\n' "$SHA" > "$W/gh/actions_runs_$id"
    for j in "$@"; do
        n=$((n + 1))
        jobs="$jobs${jobs:+,}{\"conclusion\":\"failure\",\"name\":\"$j\",\"id\":$id$n}"
    done
    printf '{"jobs":[%s]}\n' "$jobs" > "$W/gh/actions_runs_${id}_attempts_1_jobs_per_page_100"
}
red() { out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
fresh() { rm -f "$W/cp/red-main.json" "$LIST"; green; chief active; threads "$(t chief-1 running)"; }
state() { jq -r "$1" "$W/cp/red-main.json"; }
orders() { grep -c '^ORDER delegate' <<< "$out"; }
close() { red close "$1" "#5" scripts/x/test-a.sh "$2" "add the row" open "not in the list, did not run, no one looks"; }

fresh
red event 'x1; rm'
if [ "$rc" = 2 ] && [ ! -f "$W/cp/red-main.json" ]; then ok "a run id that is no number is refused"; else bad "a run id that is no number is refused"; fi
run 10 lint
sed -i.bak 's/"head_branch":"main"/"head_branch":"topic"/' "$W/gh/actions_runs_10"
red event 10
if [ "$rc" = 2 ] && [ ! -f "$W/cp/red-main.json" ]; then ok "a run that is not main's is refused"; else bad "a run that is not main's is refused"; fi

fresh
run 11 lint ci-gate "shell-unit-shard (ubuntu-latest, 2)" "shell-unit (ubuntu-latest)" bun-suites-result "bun-suites (1)"
printf '2026-01-01T00:00:00Z [FAIL] scripts/x/test-a.sh (rc=1, 3s)\n' > "$W/gh/actions_jobs_113_logs"
red event 11
if [ "$(orders)" = 1 ]; then ok "a red run starts one worker, whatever failed"; else bad "a red run starts one worker, whatever failed"; fi
has "a failing suite is named from the shard log" "- scripts/x/test-a.sh"
has "a failing job is named" "- lint"
hasnt "the gate job is no cause beside a red one" "- ci-gate"
hasnt "the aggregate job is no cause beside its suites" "- shell-unit (ubuntu-latest)"
hasnt "a result job is no cause beside its red job" "- bun-suites-result"
has "the brief carries a retask block" "RETASK CHANNEL:"

red started e1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
run 12 lint docs
red event 12
has "a second red goes to the same worker" "ORDER send w-1"
has "with what is new" "new in this episode: docs"
hasnt "and starts no second one" "ORDER delegate"
red event 12
hasnt "a replayed delivery sends nothing" "ORDER send"

close e1 defect
if [ "$rc" = 2 ] && [ ! -f "$LIST" ]; then ok "no close while main is red"; else bad "no close while main is red"; fi
green 13
red close e1 "#5" suite defect "" "done" why
if [ "$rc" = 2 ] && [ ! -f "$LIST" ]; then ok "no close with a part of the lesson missing"; else bad "no close with a part of the lesson missing"; fi
close e1 defect
has "the lesson goes to the chief" "ORDER chief chief-1"
hasnt "a first of its class is not flagged" "SECOND TIME"
if [ "$(wc -l < "$LIST" | tr -d ' ')" = 1 ] && [ "$(state '.episodes | length')" = 0 ]; then ok "one line per episode, and it is closed"; else bad "one line per episode, and it is closed"; fi
red event 12
has "a run from before the green one is ignored" "green since"

green
run 14 lint
red event 14
has "the next red after green gets a new worker" "ORDER delegate e2"
green 15
close e2 defect
has "the same class twice is flagged" "SECOND TIME for class defect"

fresh
run 16 lint
red event 16
red started e1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
green 17
run 18 docs
red event 18
if [ "$(orders)" = 0 ]; then ok "an older red behind a green run starts nothing"; else bad "an older red behind a green run starts nothing"; fi
run 19 docs
red event 19
has "a red after green is a new episode" "ORDER delegate e2"
has "and the old lesson stays owed" "lesson is still owed"
close e1 flake
if [ "$rc" = 0 ]; then ok "the owed lesson can still be given"; else bad "the owed lesson can still be given"; fi

fresh
printf 'd\t#1\ts\tstale-run\tp\topen\nd\t#2\ts\tstale-run\tp\topen\n' > "$LIST"
run 21 lint
red event 21
green 22
close e1 stale-run
has "the third stale run goes to the operator" "3 stale runs: take the rule"

fresh
chief retired
run 20 lint
red event 20
hasnt "no active chief: no worker starts" "ORDER delegate"
has "and says so" "no active chief"
red line "kept"
has "a line waits without a chief" "1 line(s) wait"
chief active
red next
has "the kept line is sent once a chief is there" "ORDER chief chief-1"
has "and the worker starts" "ORDER delegate e1"

red started e1 w-1
threads "$(t chief-1 running),$(t w-1 settled)"
red next
has "a worker that is gone is reported" "ended without closing"
has "and replaced for the same episode" "ORDER delegate e1"
red started e1 w-2
threads "$(t chief-1 running),$(t w-2 running)"
red hand e1 "with the database owner"
red next
hasnt "a handed-on episode gets no worker" "ORDER delegate"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed." >&2; exit 1; }
echo "all cases passed"
