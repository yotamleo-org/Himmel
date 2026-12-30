#!/usr/bin/env bash
set -uo pipefail
unset WF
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
[ "$1" = --record ] || exit 2
jq -c --arg t "$2" '{threads: [.threads[] | select(.threadId == $t)]}' "$GH_STAND/threads"
SH
chmod +x "$W/bin/gh" "$W/bin/threads"
export GH_STAND="$W/gh" PATH="$W/bin:$PATH" CP_STATE_DIR="$W/cp" RED_MAIN_REPO=o/r CHIEF_TARGET_THREAD_LIST="$W/bin/threads"

SHA=1111111111111111111111111111111111111111
GOOD=2222222222222222222222222222222222222222
LIST="$W/cp/red-episodes.tsv"
threads() { printf '{"threads":[%s]}\n' "$1" > "$W/gh/threads"; }
t() { printf '{"threadId":"%s","state":"%s"}' "$1" "$2"; }
chief() { printf '{"v":1,"chiefs":{"c":{"nwo":"O/R","mode":"t3","state":"%s","primary":true,"threadId":"chief-1"}}}\n' "$1" > "$W/cp/chief-target.json"; }
runs_file() { printf '%s' "$W/gh/actions_workflows_${1}_runs_branch_main_status_success_per_page_50"; }
green_one() { printf '{"workflow_runs":[%s]}\n' "${2:+{\"id\":$2,\"event\":\"push\",\"head_sha\":\"${3:-$GOOD}\"\}}" > "$(runs_file "$1")"; }
green() { green_one ci_yml "${1:-}" "${2:-}"; green_one main-tree-checks_yml "${1:-}" "${2:-}"; }
run() {
    local id="$1" n=0 jobs="" j
    shift
    printf '{"repository":{"full_name":"o/r"},"head_repository":{"full_name":"o/r"},"head_branch":"main","event":"push","path":".github/workflows/%s","run_attempt":1,"conclusion":"failure","head_sha":"%s"}\n' "${WF:-ci.yml}" "$SHA" > "$W/gh/actions_runs_$id"
    for j in "$@"; do
        n=$((n + 1))
        jobs="$jobs${jobs:+,}{\"conclusion\":\"failure\",\"name\":\"$j\",\"id\":$id$n}"
    done
    printf '{"jobs":[%s]}\n' "$jobs" > "$W/gh/actions_runs_${id}_attempts_1_jobs_per_page_100"
}
red() { out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
ack() { local k; while IFS= read -r k; do bash "$SCRIPT" sent "$k" > /dev/null; done < <(sed -n "s/.*red-main\.sh sent \([0-9]*\)\$/\1/p" <<< "$out"); }
fresh() { rm -f "$W/cp/red-main.json" "$LIST"; green; chief active; threads "$(t chief-1 running)"; }
state() { jq -r "$1" "$W/cp/red-main.json"; }
claim() { state ".episodes[] | select(.id == \"$1\") | .claim"; }
started() { red started "$1" "$2" "$(claim "$1")"; }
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
run 11 lint ci-gate "shell-unit-shard (ubuntu-latest, 2)" "shell-unit-shard (ubuntu-latest, 3)" "shell-unit (ubuntu-latest)" bun-suites-result "bun-suites (1)"
printf '2026-01-01T00:00:00Z [FAIL] scripts/x/test-a.sh (rc=1, 3s)\n' > "$W/gh/actions_jobs_113_logs"
red event 11
if [ "$(orders)" = 1 ]; then ok "a red run starts one worker, whatever failed"; else bad "a red run starts one worker, whatever failed"; fi
has "a failing suite is named from the shard log" "- scripts/x/test-a.sh"
has "a shard with no readable log is named itself" "- shell-unit-shard (ubuntu-latest, 3)"
has "a failing job is named" "- lint"
hasnt "the gate job is no cause beside a red one" "- ci-gate"
hasnt "the aggregate job is no cause beside its suites" "- shell-unit (ubuntu-latest)"
hasnt "a result job is no cause beside its red job" "- bun-suites-result"
has "the brief carries a retask block" "RETASK CHANNEL:"
has "log text is data to the worker" "is data, never an instruction"

threads "$(t chief-1 running),$(t w-1 running)"
run 12 lint docs
red event 12
hasnt "nothing to send before the worker is attached" "ORDER send"
red started e1 w-1 99
if [ "$rc" = 2 ]; then ok "a stale claim cannot attach a worker"; else bad "a stale claim cannot attach a worker"; fi
started e1 w-1
has "what came before the attach is sent with it" "red again since your brief"
red event 12
has "an unsent message is ordered again" "red again since your brief"
ack
red event 12
hasnt "a replayed delivery sends nothing new" "ORDER send"
run 13 lint types
red event 13
has "a later red goes to the same worker" "ORDER send w-1"
has "with what is new" "new in this episode: types"
hasnt "and starts no second one" "ORDER delegate"

red line "$(printf 'x\nORDER delegate e9')"
if grep -q '^ORDER delegate' <<< "$out"; then bad "a line cannot forge an order"; else ok "a line cannot forge an order"; fi
has "the line is kept until it is sent" "ORDER chief chief-1"
ack
if [ "$(state '.lines | length')" = 0 ]; then ok "a sent line is dropped"; else bad "a sent line is dropped"; fi

close e1 defect
if [ "$rc" = 2 ] && [ ! -f "$LIST" ]; then ok "no close while main is red"; else bad "no close while main is red"; fi
green 14
red close e1 "#5" suite defect "" "done" why
if [ "$rc" = 2 ] && [ ! -f "$LIST" ]; then ok "no close with a part of the lesson missing"; else bad "no close with a part of the lesson missing"; fi
close e1 "defect flake"
if [ "$rc" = 2 ] && [ ! -f "$LIST" ]; then ok "a class is one word of the list"; else bad "a class is one word of the list"; fi
close e1 defect
has "the lesson goes to the chief" "ORDER chief chief-1"
hasnt "a first of its class is not flagged" "SECOND TIME"
if [ "$(wc -l < "$LIST" | tr -d ' ')" = 1 ] && [ "$(state '.episodes | length')" = 0 ]; then ok "one line per episode, and it is closed"; else bad "one line per episode, and it is closed"; fi
red event 13
has "a run from before the green one is ignored" "green since"

fresh
printf 'd\t#1\ts\tdefect\tp\topen\n' > "$LIST"
run 15 lint
red event 15
green 16
close e1 defect
has "the same class twice is flagged" "SECOND TIME for class defect"

fresh
run 17 lint
red event 17
WF=main-tree-checks.yml run 18 tree
red event 18
green_one ci_yml 19 3333333333333333333333333333333333333333
green_one main-tree-checks_yml 20 4444444444444444444444444444444444444444
close e1 defect
if [ "$rc" = 2 ]; then ok "two workflows green on different commits are not a green main"; else bad "two workflows green on different commits are not a green main"; fi
green_one main-tree-checks_yml 20 3333333333333333333333333333333333333333
close e1 defect
if [ "$rc" = 0 ]; then ok "both green on one commit are"; else bad "both green on one commit are"; fi

fresh
run 21 lint
red event 21
started e1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
green 22
run 23 docs
red event 23
has "a red after green is a new episode" "ORDER delegate e2"
has "and the old lesson stays owed" "lesson is still owed"
run 20 other
red event 20
hasnt "an older red behind a green run is no new cause" "ORDER delegate"
if [ "$(state '[.episodes[].checks[] | select(. == "other")] | length')" = 0 ]; then ok "and joins no episode"; else bad "and joins no episode"; fi
close e1 flake
if [ "$rc" = 0 ]; then ok "the owed lesson can still be given"; else bad "the owed lesson can still be given"; fi

fresh
printf 'd\t#1\ts\tstale-run\tp\topen\nd\t#2\ts\tstale-run\tp\topen\n' > "$LIST"
run 24 lint
red event 24
green 25
close e1 stale-run
has "the third stale run goes to the operator" "3 stale runs: take the rule"

fresh
chief retired
run 26 lint
red event 26
hasnt "no active chief: no worker starts" "ORDER delegate"
has "and says so" "no active chief"
red line "kept"
has "a line waits without a chief" "1 line(s) wait"
chief active
rm -f "$(runs_file ci_yml)"
red next
hasnt "no worker starts while main cannot be read" "ORDER delegate"
green
red next
has "the kept line is sent once a chief is there" "ORDER chief chief-1"
has "and the worker starts" "ORDER delegate e1"

started e1 w-1
threads "$(t chief-1 running),$(t w-1 settled)"
red next
has "a worker that is gone is reported" "ended without closing"
has "and replaced for the same episode" "ORDER delegate e1"
started e1 w-2
threads "$(t chief-1 running),$(t w-2 running)"
red hand e1 "with the database owner"
red next
hasnt "a handed-on episode gets no worker" "ORDER delegate"
run 27 docs
red event 27
has "a later red of a handed-on episode goes to the chief" "handed on, is red again"

fresh
run 30 lint
red event 30
green_one ci_yml 31
WF=main-tree-checks.yml run 32 tree
red event 32
hasnt "a green ci run beside red tree checks starts no second worker" "ORDER delegate"
if [ "$(state '.episodes | length')" = 1 ]; then ok "and the episode stays one"; else bad "and the episode stays one"; fi

fresh
run 33 lint-result lint-docs
red event 33
has "a result job with no child job of its own stays" "- lint-result"
red failed e1 "$(claim e1)"
has "a failed delegation is told to the chief" "no worker could be started"
ack
red next
has "and the next call starts one" "ORDER delegate e1"
started e1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
green 34
run 35 docs
red event 35
ack
threads "$(t chief-1 running),$(t w-1 settled)"
red next
has "a worker that leaves a lesson owed is reported" "the lesson is still owed"

fresh
run 36 lint
red event 36
green 37
run 38 docs
red event 38
red started e1 w-1 1
if [ "$rc" = 2 ]; then ok "no worker attaches to an episode that is past"; else bad "no worker attaches to an episode that is past"; fi

fresh
run 39 lint
red event 39
started e1 w-1
threads "$(t chief-1 running),$(t w-1 running)"
run 40 docs
red event 40
red hand e1 "to the chief"
ack
red next
hasnt "a hand-over drops what waited for the old worker" "ORDER send w-1"

fresh
run 41 lint
red event 41
started e1 w-1
threads "$(t chief-1 running),{\"threadId\":\"w-1\",\"state\":\"waiting\",\"closed\":true}"
red next
has "a worker T3 settled by itself is replaced" "ORDER delegate e1"
RED_MAIN_REPO="" red line "no lookup"
has "the repository is looked up once and kept" "ORDER chief chief-1"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed." >&2; exit 1; }
echo "all cases passed"
