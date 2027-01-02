#!/usr/bin/env bash
# standalone-cli: chief — `look` runs in the five-minute state feed; `close` ends a red episode with its lesson
# shellcheck disable=SC2016
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || { echo "red-main: cannot load scripts/lib/prim.sh" >&2; exit 1; }
GH_READ_BIN="$ROOT/scripts/lib/gh-read.sh"
SEND="${RED_MAIN_SEND:-$ROOT/scripts/t3/t3-send.sh}"
CP_DIR="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
FILE="$CP_DIR/red-main.json"
LIST="$CP_DIR/red-episodes.tsv"
CLASSES="stale-run merge-skew timing environment selector-miss workflow defect flake other"
die() { echo "red-main: $2" >&2; exit "$1"; }
no() { echo "red-main: $2" >&2; return "$1"; }
usage() { die 2 "usage: red-main.sh look | event <run id> | close <episode> <merges> <suites> <class> <prevention> done|open <in list, ran there, why unseen>"; }

upd() { STATE="$(jq -c "$@" <<< "$STATE")" || die 1 "state update failed; nothing written"; }
get() { jq -r "$@" <<< "$STATE"; }
save() { printf '%s\n' "$STATE" | atomic_write "$FILE" || die 1 "cannot write $FILE"; }
flat() { printf '%s' "$1" | tr '\t\r\n' '   '; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
clean() { printf '%s' "$1" | tr -cd "A-Za-z0-9 ._/():,&|'=+-" | cut -c1-120; }

chief_thread() {
    jq -r --arg n "$REPO" '[.chiefs[] | select(.mode == "t3" and .state == "active" and .primary == true
        and ((.nwo // "") | ascii_downcase) == ($n | ascii_downcase)) | .threadId] | .[0] // empty' "$CP_DIR/chief-target.json" 2>/dev/null
}

tell() {
    local e chief text
    e="$(get '[.episodes[] | select(.state != "past")] | last | select((.tell // [] | length) > 0) | .id')"
    [ -n "$e" ] || return 0
    chief="$(chief_thread)"
    [ -n "$chief" ] || { no 1 "no active chief; the message waits for the next pass"; return; }
    text="$(get --arg e "$e" '([.episodes[] | select(.state == "past") | .id + (if (.tell // []) == [] then "" else " (failed: \(.tell | join(", ")))" end)] | join(", ")) as $owed | .episodes[] | select(.id == $e) | . as $ep
        | (.tell | map(($ep.in[.] // $ep.runs[-1].id) as $run | if $ep.told or $run != $ep.runs[0].id then "\(.) (run \($run))" else . end) | join(", ")) as $new
        | if .told then "red main \($e): also failing: \($new)"
          else "red main \($e): main is red since run \(.runs[0].id) at \(.first[0:9]). Failing: \($new). Start or name one worker for it; docs/handover/chief-sections/main-red.md says how it is repaired and closed."
              + (if $owed == "" then "" else " Lesson still owed: \($owed)." end) end')"
    printf '%s\n' "$text" | bash "$SEND" --refuse-settled --idempotency-key "red-main-$e-$(printf '%s' "$text" | cksum | cut -d' ' -f1)" "$chief" - ||
        { no 1 "not sent; the message waits for the next pass"; return; }
    upd --arg e "$e" '.episodes |= map(if .id == $e then .tell = [] | .told = true else . end)'
}

tell_issues() {
    local to key rc=0
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        to=""
        if [[ "$key" == robot-fault-* ]] && [ -s "$CP_DIR/updates-thread" ]; then
            to="$(head -n 1 "$CP_DIR/updates-thread")"
            set --
        fi
        if [ -z "$to" ]; then
            to="$(chief_thread)"
            set -- --refuse-settled
        fi
        [ -n "$to" ] || { no 1 "no active chief; $key waits for the next pass"; rc=1; continue; }
        get --arg k "$key" '.waiting[] | select(.key == $k) | .line' | bash "$SEND" "$@" --idempotency-key "$key" "$to" - ||
            { no 1 "not sent; $key waits for the next pass"; rc=1; continue; }
        upd --arg k "$key" '.waiting |= map(select(.key != $k))'
        save
    done <<< "$(get '.waiting // [] | .[].key')"
    return "$rc"
}

failed_checks() {
    local run="$1" attempt="$2" d concl name id os log suites suite rc
    d="$(tmpdir)" || return 1
    "$GH_READ_BIN" api "repos/$REPO/actions/runs/$run/attempts/$attempt/jobs?per_page=30" --paginate \
        --jq '.jobs[] | [.conclusion // "none", .name, .id] | @tsv' > "$d/jobs" || { rm -rf "$d"; return 1; }
    : > "$d/suites"; : > "$d/plain"
    while IFS=$'\t' read -r concl name id; do
        case "$concl" in failure|timed_out|cancelled) ;; *) continue ;; esac
        name="${name/ (dispatch verify)/}"
        case "$name" in
            "shell-unit-shard"*)
                os="${name#*(}"; os="${os%%,*}"; os="${os%)}"
                if ! log="$("$GH_READ_BIN" api --allow-escape-sequences "repos/$REPO/actions/jobs/$id/logs")"; then
                    echo "red-main: no log for job $id; the shard job is the check" >&2
                    log=""
                fi
                suites="$(printf '%s\n' "$log" | sed -n -e 's/.*\[FAIL\] \([^ ]*\) (rc=.*/\1/p' -e 's/.*\[CAP EXCEEDED\] \([^ ]*\) (ran .*/\1/p' | sort -u)"
                [ -n "$suites" ] || printf '%s\t%s\n' "$(clean "$name")" "shell-unit ($(clean "$os"))" >> "$d/suites"
                while IFS= read -r suite; do
                    [ -z "$suite" ] || printf '%s\t%s\n' "$(clean "$suite")" "shell-unit ($(clean "$os"))" >> "$d/suites"
                done <<< "$suites" ;;
            *) printf '%s\t%s\n' "$(clean "$name")" "$(clean "$name")" >> "$d/plain" ;;
        esac
    done < "$d/jobs"
    awk -F'\t' 'FILENAME == ARGV[1] { seen[$2] = 1; print; next } !($1 in seen)' "$d/suites" "$d/plain" | sort -u |
        awk -F'\t' '{ name[NR] = $1 } END { for (i = 1; i <= NR; i++) {
            if (name[i] == "ci-gate" && NR > 1) continue
            if (name[i] ~ /-result$/) { stem = substr(name[i], 1, length(name[i]) - 7); twin = 0; child = stem " ("
                for (j = 1; j <= NR; j++) if (name[j] == stem || index(name[j], child) == 1) twin = 1
                if (twin) continue }
            print name[i] } }' > "$d/out"
    rc=$?
    [ "$rc" != 0 ] || cat "$d/out"
    rm -rf "$d"
    return "$rc"
}

green_shas() {
    "$GH_READ_BIN" api "repos/$REPO/actions/workflows/$1/runs?branch=main&status=success&per_page=50" \
        --jq ".workflow_runs[] | select(.id >= $2 and .event != \"pull_request\") | .head_sha"
}

green_commit() {
    local ci tree rc
    ci="$(green_shas ci.yml "$1")" || return 2
    tree="$(green_shas main-tree-checks.yml "$2")" || return 2
    [ -n "$ci" ] && [ -n "$tree" ] || return 1
    grep -Fxq -f <(printf '%s\n' "$ci") <<< "$tree"
    rc=$?
    return "$rc"
}

guard_passed() {
    local ids id concl
    ids="$("$GH_READ_BIN" api "repos/$REPO/actions/workflows/proofs-nightly.yml/runs?branch=main&status=completed&per_page=50" \
        --jq ".workflow_runs[] | select(.id >= $1) | .id")" || return 2
    for id in $ids; do
        concl="$("$GH_READ_BIN" api "repos/$REPO/actions/runs/$id/jobs?per_page=30" --paginate \
            --jq '.jobs[] | select(.name == "guard-corpus-full") | .conclusion // "none"')" || return 2
        case "$concl" in ''|skipped|cancelled) ;; success) return 0 ;; *) return 1 ;; esac
    done
    return 1
}

knockout_passed() {
    local shas
    shas="$(green_shas knockout-gate.yml "$1")" || return 2
    [ -n "$shas" ]
}

green_and_guard() {
    green_commit "$1" "$2" || return
    [ "$3" = 0 ] || guard_passed "$3" || return
    [ "${4:-0}" = 0 ] || knockout_passed "$4"
}

green_after() {
    case "$1" in
        ci.yml) green_and_guard "$2" 0 "$3" "$4" ;;
        proofs-nightly.yml|knockout-gate.yml) green_and_guard 0 0 "$3" "$4" ;;
        *) green_and_guard 0 "$2" "$3" "$4" ;;
    esac
}

green_since() {
    local ci tree guard knockout
    read -r ci tree guard knockout <<< "$(get --arg e "$1" '.episodes[] | select(.id == $e)
        | "\([.runs[] | select(.wf == "ci.yml") | .id] | max // 0) \([.runs[] | select(.wf == "main-tree-checks.yml") | .id] | max // 0) \(.guard // 0) \(.knockout // 0)"')"
    green_and_guard "$ci" "$tree" "$guard" "$knockout"
}

do_event() {
    local run="$1" info repo head branch event path attempt concl sha workflow checks check cur rc guard=0 knockout=0 new='[]'
    info="$("$GH_READ_BIN" api "repos/$REPO/actions/runs/$run" --jq '[(.repository.full_name // "-" | ascii_downcase),
        (.head_repository.full_name // "-" | ascii_downcase), .head_branch // "-", .event // "-", .path // "-",
        .run_attempt, .conclusion // "none", .head_sha // "-"] | @tsv')" || { no 1 "cannot read run $run"; return; }
    IFS=$'\t' read -r repo head branch event path attempt concl sha <<< "$info"
    [ "$repo" = "$(lower "$REPO")" ] && [ "$head" = "$(lower "$REPO")" ] && [ "$branch" = main ] || { no 2 "run $run is not a run of $REPO's main"; return; }
    case "$event" in push|schedule|workflow_dispatch) ;; *) no 2 "run $run is a $event run"; return ;; esac
    workflow="${path##*/}"
    case "$workflow" in ci.yml|main-tree-checks.yml|proofs-nightly.yml|knockout-gate.yml) ;; *) no 2 "run $run is of another workflow"; return ;; esac
    case "$concl" in failure|timed_out|startup_failure) ;; *) no 2 "run $run is not red ($concl)"; return ;; esac
    checks="$(failed_checks "$run" "$attempt")" || { no 1 "cannot read the jobs of run $run"; return; }
    if [ "$workflow" = proofs-nightly.yml ]; then
        checks="$(grep -Fx guard-corpus-full <<< "$checks")" || return 0
    fi
    [ -n "$checks" ] || checks="$workflow did not start"
    while IFS= read -r check; do
        [ -z "$check" ] || new="$(jq -c --arg c "$check" '. + [$c]' <<< "$new")"
    done <<< "$checks"

    ! grep -Fxq guard-corpus-full <<< "$checks" || guard="$run"
    [ "$workflow" != knockout-gate.yml ] || knockout="$run"
    green_after "$workflow" "$run" "$guard" "$knockout"; rc=$?
    [ "$rc" != 2 ] || { no 1 "cannot read main's runs"; return; }
    [ "$rc" != 0 ] || { echo "main has been green since run $run; ignored"; return 0; }
    cur="$(get '[.episodes[] | select(.state != "past") | .id] | last // empty')"
    if [ -n "$cur" ]; then
        green_since "$cur"; rc=$?
        [ "$rc" != 2 ] || { no 1 "cannot read main's runs"; return; }
        if [ "$rc" = 0 ]; then
            upd --arg e "$cur" '.episodes |= map(if .id == $e then .state = "past" else . end)'
            cur=""
        fi
    fi
    if [ -z "$cur" ]; then
        upd --arg sha "$sha" '.seq += 1 | .seq as $s | .episodes += [{id: "e\($s)", first: $sha, runs: [], checks: [], tell: [], told: false, state: "open"}]'
        cur="e$(get .seq)"
    elif [ "$(get --arg e "$cur" --arg r "$run/$attempt" '.episodes[] | select(.id == $e) | any(.runs[]; "\(.id)/\(.attempt)" == $r)')" = true ]; then
        return 0
    fi
    upd --arg e "$cur" --argjson new "$new" --argjson id "$run" --argjson att "$attempt" --arg wf "$workflow" --argjson g "$guard" --argjson ko "$knockout" \
        '.episodes |= map(if .id == $e then .guard = ([.guard // 0, $g] | max) | .knockout = ([.knockout // 0, $ko] | max) | .tell = ((.tell // []) + ($new - .checks)) | .in = ((.in // {}) + ($new - .checks | map({(.): $id}) | add // {})) | .checks = (.checks + $new | unique)
            | .runs += [{id: $id, attempt: $att, wf: $wf}] else . end)'
}

do_look() {
    local wf rows="" key rc=0
    for wf in ci.yml main-tree-checks.yml proofs-nightly.yml knockout-gate.yml; do
        rows="$rows$("$GH_READ_BIN" api "repos/$REPO/actions/workflows/$wf/runs?branch=main&status=completed&per_page=50" \
            --jq '.workflow_runs[] | select((.event | IN("push", "schedule", "workflow_dispatch")) and (.conclusion | IN("failure", "timed_out", "startup_failure")))
                | "\(.id)/\(.run_attempt)"')"$'\n' || { no 1 "cannot read the finished runs of $wf"; return; }
    done
    upd --arg rows "$rows" '($rows | split("\n")) as $now | .seen = (if .seen then [.seen[] | select(IN($now[]))] else $now - [""] end)'
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        [ "$(get --arg k "$key" 'any(.seen[]; . == $k) or any(.episodes[].runs[]; "\(.id)/\(.attempt)" == $k)')" = false ] || continue
        do_event "${key%/*}" < /dev/null || { rc=1; continue; }
        upd --arg k "$key" '.seen += [$k]'
        save
    done <<< "$(sort -n <<< "$rows")"
    return "$rc"
}

look_issues() {
    local rows open new n at by ours title
    if ! { rows="$("$GH_READ_BIN" api "repos/$REPO/issues?state=open&per_page=100" --paginate \
            --jq '.[] | select(.pull_request == null) | [.number, .updated_at, .user.login // "unknown",
                ((.author_association | IN("OWNER", "MEMBER", "COLLABORATOR")) or .user.login == "github-actions[bot]"), .title] | @json')" &&
        open="$(jq -cs 'map(.[0]) | unique' <<< "$rows")" &&
        new="$(jq -rs --argjson was "$(get .issues)" 'if $was == null then empty else unique_by(.[0])[] end
            | select(.[0] | IN($was[]) | not) | map(tostring | gsub("[\t\r\n]"; " ") | gsub("[^\\p{L}\\p{M}\\p{N} ._/():,&|\u0027=+-]"; "") | .[0:120]) | @tsv' <<< "$rows")"; }; then
        no 1 "cannot read the open issues"
        return
    fi
    while IFS=$'\t' read -r n at by ours title; do
        [ -n "$n" ] || continue
        if [ "$ours" = true ]; then title=": \"$title\""; else title=" (title not shown, from outside)"; fi
        upd --arg k "new-issue-$n-$at" --arg l "new issue #$n by $by$title" '.waiting += [{key: $k, line: $l}]'
    done <<< "$new"
    upd --argjson open "$open" '.issues = $open'
}

look_alerts() {
    local rows open new n row
    if ! { rows="$("$GH_READ_BIN" api "repos/$REPO/dependabot/alerts?state=open&per_page=100" --paginate \
            --jq '.[] | [.number, .security_advisory.severity, .security_vulnerability.package.name, .dependency.manifest_path,
                .security_vulnerability.first_patched_version.identifier // "none yet"] | @json')" &&
        open="$(jq -cs 'map(.[0]) | unique' <<< "$rows")" &&
        new="$(jq -rs --argjson was "$(get '.alerts // []')" 'unique_by(.[0])[] | select(.[0] | IN($was[]) | not)
            | map(tostring | gsub("[^A-Za-z0-9 ._/@+-]"; "") | .[0:120])
            | "\(.[0])\tsecurity: \(.[1]) fault in \(.[2]) (\(.[3])), fixed in \(.[4]); Dependabot alert \(.[0])"' <<< "$rows")"; }; then
        no 1 "cannot read the security alerts"
        return
    fi
    while IFS=$'\t' read -r n row; do
        [ -z "$n" ] || upd --arg k "security-alert-$n" --arg l "$row" '.waiting += [{key: $k, line: $l}]'
    done <<< "$new"
    upd --argjson open "$open" '.alerts = $open'
}

robot_changes() {
    local prs n sha title checks verdict
    prs="$("$GH_READ_BIN" api "repos/$REPO/pulls?state=open&per_page=100" --paginate \
        --jq '.[] | select(.user.login == "dependabot[bot]") | [.number, .head.sha, .title] | @tsv')" || return 1
    while IFS=$'\t' read -r n sha title; do
        [ -n "$n" ] || continue
        checks="$("$GH_READ_BIN" api "repos/$REPO/commits/$sha/check-runs?per_page=100" --paginate \
            --jq '.check_runs[] | select(.name != "codeowner-review-gate") | [.status, .conclusion, .name]')" || return 1
        verdict="$(jq -rs 'if length == 0 or any(.[0] != "completed") then "running"
            else map(select(.[1] | IN("success", "neutral", "skipped") | not) | .[2]) | unique
                | map(gsub("[^A-Za-z0-9 ._/():,-]"; "") | .[0:60])
                | if . == [] then "green" else "red: " + (.[:10] | join(", ")) + (if length > 10 then " and \(length - 10) more" else "" end) end end' <<< "$checks")" || return 1
        [ "$verdict" != running ] || return 2
        printf '#%s %s, %s\n' "$n" "$(clean "$title")" "$verdict"
    done <<< "$prs"
}

robot_runs() {
    local named
    named="$("$GH_READ_BIN" api "repos/$REPO/contents/.github/dependabot.yml?ref=main" --jq '.content | gsub("\n"; "") | @base64d
        | [split("\n")[] | capture("^\\s*(-|directory:)\\s*[\"\u0027]?(?<d>/[^\"\u0027\\s]*)").d] | tojson')" && [ "${named:-[]}" != "[]" ] || return 1
    "$GH_READ_BIN" api "repos/$REPO/actions/runs?event=dynamic&per_page=100" --jq '[.workflow_runs[]
        | select(.path == "dynamic/dependabot/dependabot-updates" and .status == "completed")
        | select((.created_at | fromdate) > now - 8 * 86400)
        | .what = (.display_title | capture("^(?<e>[^ ]+ in [^ ,]+)[^ ]*(, [^ ]+)*(?<f>( for .*?)?)( - Update.*)?$") // {e: .display_title, f: ""} | .e + .f)
        | .kind = (if .what | test(" for ") then .what else (.what | split(" in ")[0]) end)]
        | group_by(.kind)[] | (map(.created_at | fromdate) | max) as $last | map(select((.created_at | fromdate) > $last - 3600))
        | group_by(.what)[] | max_by(.id) | select(.conclusion != "success")
        | select((.what | capture(" in (?<d>/[^ ]*)") // {d: "/"} | .d | sub("^/[.]$"; "/")) | IN('"$named"'[]))
        | "Dependabot could not look for \(.what | gsub("[^A-Za-z0-9 ._/@,-]"; "") | .[0:120]): run \(.id)"'
}

look_robots() {
    local changes runs rc now
    changes="$(robot_changes)"; rc=$?
    [ "$rc" != 2 ] || return 0
    if [ "$rc" != 0 ] || ! runs="$(robot_runs)"; then
        no 1 "cannot read the robots' changes"
        return
    fi
    now="$(printf '%s\n%s\n' "$changes" "$runs" | jq -Rsc 'split("\n") | map(select(. != ""))')" || { no 1 "cannot list the robots' changes"; return; }
    upd --argjson now "$now" --arg k "$(cksum <<< "$now" | cut -d' ' -f1)-$(date +%s)" '
        def lines: map("- " + .) | join("\n");
        ($now - (.robots // [])) as $new | (.waiting // []) as $was
        | ($now | map(select(startswith("#")))) as $changes
        | ($new | map(select(endswith(", green") | not))) as $faults
        | if $new != [] and (($new | any(endswith(", green"))) or ($was | any(.key | startswith("robots-")))) then
            .waiting = ($was | map(select(.key | startswith("robots-") | not)))
                + (if $changes | any(endswith(", green")) then [{key: "robots-\($k)",
                    line: ("package updates from Dependabot, one question for all green ones:\n" + ($changes | lines))}] else [] end)
          else . end
        | if $faults != [] then .waiting += [{key: "robot-fault-\($k)", line: ("package updates from Dependabot that need a repair:\n" + ($faults | lines))}] else . end
        | .robots = $now'
}

look_updates() {
    local waits stopped now
    if ! { waits="$("$GH_READ_BIN" api "repos/$REPO/pulls?state=open&per_page=100" --paginate \
            --jq '.[] | select(.user.login == "github-actions[bot]" and (.head.ref // "" | startswith("chore/update-")) and (.created_at | fromdate) < now - 172800)
                | "#\(.number) waits for its reader since \(.created_at[:10]): \(.title | gsub("[^A-Za-z0-9 ._/():-]"; "") | .[0:120])"')" &&
        stopped="$("$GH_READ_BIN" api "repos/$REPO/actions/workflows/update-proposals.yml/runs?branch=main&status=completed&per_page=100" \
            --jq '[.workflow_runs[] | {conclusion, old: ((.created_at | fromdate) < now - 172800)}]
                | select(any(.[]; .old) and (any(.[]; .conclusion == "success" and (.old | not)) | not))
                | "the nightly run that proposes updates has not succeeded for two days (update-proposals.yml)"')"; }; then
        no 1 "cannot read the proposed updates"
        return
    fi
    now="$(printf '%s\n%s\n' "$waits" "$stopped" | jq -Rsc 'split("\n") | map(select(. != ""))')" || { no 1 "cannot list the proposed updates"; return; }
    upd --argjson now "$now" --arg k "$(cksum <<< "$now" | cut -d' ' -f1)-$(date +%s)" '($now - (.updates // [])) as $new
        | if $new != [] then .waiting += [{key: "robot-fault-update-\($k)", line: ("updates of skills that wait for more than two days:\n" + ($new | map("- " + .) | join("\n")))}] else . end
        | .updates = $now'
}

do_close() {
    local e="$1" field rc key n note=""
    [ "$(get --arg e "$e" 'any(.episodes[]; .id == $e)')" = true ] || die 2 "no open episode $e"
    for field in "$@"; do
        [ -n "${field//[[:space:]]/}" ] || die 2 "every part of the lesson is needed"
    done
    case "$4" in *[!a-z-]*) die 2 "class is one of: $CLASSES" ;; esac
    case " $CLASSES " in *" $4 "*) ;; *) die 2 "class is one of: $CLASSES" ;; esac
    case "$6" in done|open) ;; *) die 2 "the prevention is done or open" ;; esac
    if [ "$(get --arg e "$e" '.episodes[] | select(.id == $e) | .state')" != past ]; then
        green_since "$e"; rc=$?
        [ "$rc" != 2 ] || die 1 "cannot read main's runs"
        [ "$rc" = 0 ] || die 2 "main is not green yet; close $e when it is"
    fi
    key="$(get --arg e "$e" '.episodes[] | select(.id == $e) | "\(.first)/\($e)"')"
    if ! { [ -f "$LIST" ] && awk -F'\t' -v k="$key" '$7 == k { f = 1 } END { exit !f }' "$LIST"; }; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%F)" "$(flat "$2")" "$(flat "$3")" "$4" "$(flat "$5")" "$6" "$key" >> "$LIST" ||
            die 1 "cannot write $LIST"
    fi
    n="$(awk -F'\t' -v c="$4" '$4 == c' "$LIST" | wc -l | tr -d ' ')"
    if [ "$4" = stale-run ] && [ "$n" -ge 3 ]; then
        note=" $n stale runs: take the rule that lets an old green run merge to the operator, with these numbers."
    fi
    if [ "$n" = 2 ]; then note="$note SECOND TIME for class $4: its prevention goes to the front."
    elif [ "$n" -gt 2 ]; then note="$note Class $4 seen $n times: its prevention goes to the front."
    fi
    upd --arg e "$e" '.episodes |= map(select(.id != $e))'
    save
    echo "red main $e closed: $2, $3, $4; prevention ($6): $5; $7. List: $LIST.$note"
}

run_locked() {
    local cmd="$1" rc=0
    shift
    STATE='{"v":1,"seq":0,"episodes":[]}'
    if [ -f "$FILE" ]; then
        STATE="$(jq -ce 'select(.v == 1 and (.episodes | type) == "array")' "$FILE")" || die 1 "$FILE is unreadable; nothing written"
    fi
    REPO="${RED_MAIN_SLUG:-$(get '.repo // empty')}"
    [ -n "$REPO" ] || REPO="$(cd "$ROOT" && "$GH_READ_BIN" repo view --json nameWithOwner --jq .nameWithOwner)"
    [ -n "$REPO" ] || die 1 "cannot tell which repository this is"
    upd --arg r "$REPO" '.repo = $r'
    if [ "$cmd" = close ]; then do_close "$@"; return; fi
    "do_$cmd" "$@" || rc=$?
    if [ "$cmd" = look ]; then
        look_issues || rc=1
        look_alerts || rc=1
        look_robots || rc=1
        look_updates || rc=1
    fi
    save
    tell || rc=1
    save
    [ "$cmd" != look ] || tell_issues || rc=1
    return "$rc"
}

[ "$#" -ge 1 ] || usage
cmd="$1"; shift
case "$cmd:$#" in look:0|close:7) ;;
    event:1) case "$1" in ''|0*|*[!0-9]*) die 2 "run id is not a number" ;; esac
        [ "${#1}" -le 18 ] || die 2 "run id is not a number" ;;
    *) usage ;;
esac
command -v jq >/dev/null 2>&1 || die 1 "jq is required"
mkdir -p "$CP_DIR" || die 1 "cannot make $CP_DIR"
with_lock "$FILE.lock" run_locked "$cmd" "$@"
