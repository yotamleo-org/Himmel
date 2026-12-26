#!/usr/bin/env bash
# scripts/handover/chief-kit/line-board.sh - one row per open PR and per judged branch without a PR: what it waits for.
# Usage: line-board.sh [--tsv] [--ready-check]
# standalone-cli: chief — before a merge round, to see what each open PR waits for
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../../lib"
MAX_READ_AGE=900
WINDOW_DAYS=3
MADE=$(date '+%Y-%m-%d %H:%M')

usage() {
    cat >&2 <<'TXT'
usage: line-board.sh [--tsv] [--ready-check]

One row per open PR, and per branch with a verdict of the last 3 days and no PR.
A view, never a permission: no gate, hook or script reads it. It writes, sends, signs and starts nothing.
  --tsv          tab-separated lines with full heads
  --ready-check  for each row that would say MERGE?, run what go.sh runs before it signs: ready-check.sh, the
                 finding dispositions and the predecessor check. ready-check.sh fetches origin into the primary checkout.
Exit: 0 every source was read, 2 usage or a missing tool, 3 the board was printed but a source was missing.
TXT
    exit 2
}
TSV=0 READY=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --tsv) TSV=1 ;;
        --ready-check) READY=1 ;;
        *) usage ;;
    esac
    shift
done
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || { echo "line-board: cannot load git-clean.sh" >&2; exit 2; }
git_env_scrub
[ "$TSV" -eq 1 ] || command -v column >/dev/null 2>&1 || { echo "line-board: column not found" >&2; exit 2; }
for tool in git jq node; do command -v "$tool" >/dev/null 2>&1 || { echo "line-board: $tool not found" >&2; exit 2; }; done
for lib in prim handover-path go-gate go-head-nogo non-gating-contexts timeout-bin; do
    # shellcheck source=/dev/null
    . "$LIB/$lib.sh" || [ "$lib" = timeout-bin ] || { echo "line-board: cannot load $lib.sh" >&2; exit 2; }
done
ANCHOR="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)" || exit 2
ANCHOR="$(dirname "$ANCHOR")"
cd "$ANCHOR" || exit 2

ROWS=""
row() {
    local act="$1" ticket="$2" pr="$3" head="$4" judge="$5" ci="$6" hold="$7" go="$8" why
    why=$(printf '%s' "$9" | tr '\n\t' '  ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-200)
    ROWS="$ROWS$act"$'\t'"$ticket"$'\t'"$pr"$'\t'"$head"$'\t'"$judge"$'\t'"$ci"$'\t'"$hold"$'\t'"$go"$'\t'"$why"$'\n'
}

# shellcheck disable=SC2016  # a node program, not shell expansions
DB=$(node --input-type=module -e '
    const D = await import(process.argv[1]);
    const say = (...a) => console.log(a.map((x) => String(x ?? "-").replace(/\s+/g, " ") || "-").join("\t"));
    const R = D.resolveRoot();
    const db = D.openReader(R.dbPath);
    db.exec("BEGIN");
    const all = (sql, ...p) => db.prepare(sql).all(...p);
    if (all("SELECT value FROM meta WHERE key=?", "enabled")[0]?.value !== "1") throw new Error("the state database is off");
    const age = (at) => (at ? Math.floor((Date.parse(D.now()) - Date.parse(at)) / 1000) : -1);
    const slug = process.argv[2];
    say("age", age(all("SELECT max(lo) at FROM ingest_obs WHERE ok=1 AND complete=1 AND phase<>? AND scope=?", "discarded", `prs:${slug}`)[0].at),
        age(all("SELECT max(ended) at FROM ingest_runs WHERE outcome=? AND inputs_complete=1", "complete")[0].at));
    for (const p of all("SELECT number, branch, ticket, head, gh_state FROM prs WHERE repo=? ORDER BY number", slug))
        say(p.gh_state === "open" ? "open" : "gone", p.number, p.branch, p.ticket?.toUpperCase(), p.head);
    for (const h of all("SELECT ticket, kind, owner, until_date FROM ticket_holds WHERE released_event IS NULL"))
        say("hold", h.ticket.toUpperCase(), `${h.kind} hold of ${h.owner}${h.until_date ? ` until ${h.until_date}` : ""}`);
' "file://$(cd "$HERE/../../state" && pwd)/db.mjs" "$(go_origin_slug "$ANCHOR")" 2>&1) || {
    DB_WHY="state database: $(grep -m1 Error <<< "$DB" || tail -n 1 <<< "$DB")"
    DB=""
}
IFS=$'\t' read -r _ PR_AGE HOLD_AGE <<< "$(grep '^age' <<< "$DB")"
OPEN=$(grep '^open' <<< "$DB")
HOLDS=$(grep '^hold' <<< "$DB")
if [ -n "$DB" ]; then
    DB_WHY=""
    for age in "$PR_AGE" "$HOLD_AGE"; do
        if [ "$age" -lt 0 ]; then DB_WHY="the state database holds no complete read"
        elif [ "$age" -gt "$MAX_READ_AGE" ]; then DB_WHY="the state database read is $((age / 60)) min old"; fi
    done
fi

# shellcheck disable=SC2016  # a jq program, not shell expansions
CI=$(GH_READ_NO_MAIN_FALLBACK=1 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 60} bash "$LIB/gh-read.sh" pr list --state open --limit 200 \
    --json number,headRefOid,headRefName,title,isDraft,mergeStateStatus,statusCheckRollup,url 2>/dev/null | jq -r --argjson ng "$(ngc_json)" '
    .[] | .mergeStateStatus as $m
    | ([(.statusCheckRollup // [])[] | {n: (.name // .context // "?"), w: (.workflowName // ""), at: (.startedAt // .createdAt // ""),
        s: (if has("conclusion") then (if .status != "COMPLETED" then "run" elif (.conclusion | IN("SUCCESS", "SKIPPED", "NEUTRAL")) then "ok" else "red" end)
            elif .state == "SUCCESS" then "ok" elif (.state | IN("PENDING", "EXPECTED")) then "run" else "red" end)}
        | select((.n as $n | $ng | index($n)) == null and ((.n == "CodeRabbit" and .s == "run") | not))]
      | group_by([.w, .n]) | map(max_by(.at))) as $c
    | ($c | map(select(.s == "red").n)) as $red | ($c | map(select(.s == "run")) | length) as $run
    | (if $m == "DIRTY" then "conflict" elif ($c | length) == 0 then "none"
       elif ($red | length) > 0 then "red \($red[:3] | join(", "))" elif $run > 0 then "running" elif $m == "BEHIND" then "behind"
       elif ($m | IN("CLEAN", "UNSTABLE", "HAS_HOOKS")) then "green" elif $m == "BLOCKED" then "blocked" else "unknown" end) as $ci
    | [.number, .headRefOid, .isDraft, (.url | sub("^https://[^/]+/"; "") | sub("/pull/.*"; "")), $ci, .headRefName, .title] | @tsv') && GH_WHY="" || CI="" GH_WHY="GitHub was not readable"
# shellcheck disable=SC2329  # go-gate.sh calls it through GH
listed_title() { [ "$1 $2" = "pr view" ] && awk -F'\t' -v p="$3" '$1 == p { print $7; f = 1 } END { exit !f }' <<< "$CI"; }

ROOT=$(go_resolve_root "$ANCHOR" 2>/dev/null) && SCOPE=$(go_verdict_scope "$ANCHOR") && V="$ROOT/$SCOPE/verdicts" || V=""  # swallow-ok: an empty folder name becomes V_WHY, every row is UNKNOWN
V_WHY=""
[ -n "$V" ] && [ -d "$V" ] && [ -r "$V" ] && [ -x "$V" ] || V_WHY="cannot read the verdict folder ${V:-(unresolved)}"

LAUNCHES="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/launch-logs"
LAUNCHED_SINCE=$(jq -rn --argjson s "$GO_JUDGE_PENDING_STALE_SECS" 'now - $s | strftime("%Y-%m-%dT%H:%M:%SZ")')
LAUNCH_WHY=""
JUDGES=$(find "$LAUNCHES" -name '*.log' -mmin "-$((GO_JUDGE_PENDING_STALE_SECS / 60 + 1))" -exec cat {} + | awk -v since="$LAUNCHED_SINCE" '
    { split("", f); for (i = 1; i <= NF; i++) { k = index($i, "="); if (k) f[substr($i, 1, k - 1)] = substr($i, k + 1) } }
    f["role"] == "judge" && f["head"] != "" && f["launched"] > since { print f["head"] "\t" f["session"] "\t" f["launched"] }') || LAUNCH_WHY="cannot read the launch records in $LAUNCHES, so a running judge is not seen"

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
VERDICT_RE='^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$'
UNSIGNED=1 UNREADABLE=2
load_record() {
    local name=${1##*/} line
    R_WORD="" R_HEAD="" R_AT="" R_HDR="" R_QID=${1%/*}; R_QID=${R_QID##*/}
    go_verdict_snapshot "$1" && line=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) && [[ $line =~ $VERDICT_RE ]] || return "$UNREADABLE"
    R_WORD=${BASH_REMATCH[1]} R_HEAD=${BASH_REMATCH[2]}
    R_HDR=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) && R_AT=$(printf '%s' "$GO_VERDICT_SNAP" | go_written_at /dev/stdin) || return "$UNREADABLE"
    go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$SCOPE" "$R_QID" "${name%.md}" || return "$UNSIGNED"
}
keep_newest_older_answer() {
    if [[ $R_AT > $OLD_AT ]]; then OLD_AT=$R_AT OLD="$R_WORD@${R_HEAD:0:8} $R_QID"; fi
}
read_branch_answers() {
    local branch="$1" head="$2" pr="${3:-}" f rc
    while IFS=$'\t' read -r _ f <&4; do
        [ -n "$f" ] || continue
        [ -z "$pr" ] || [ ! -f "${f%/*}/import-pr$pr-${f##*/}" ] || continue
        rc=0; load_record "$f" || rc=$?
        if [ "$rc" -ne "$UNREADABLE" ]; then
            grep -qxF -e "branch: $branch" <<< "$R_HDR" || continue
            ! grep -q '^pr: ' <<< "$R_HDR" || continue
        fi
        if [ "$rc" -eq "$UNREADABLE" ] || { [ "$rc" -eq "$UNSIGNED" ] && { [ "$R_WORD" = NO-GO ] || [ "$R_HEAD" = "$head" ]; }; }; then
            BAD="the verdict of $R_QID cannot be read or carries no valid signature"
        elif [ "$rc" -eq "$UNSIGNED" ]; then continue
        elif [ "$R_HEAD" != "$head" ]; then
            keep_newest_older_answer
            if [ "$R_WORD" = NO-GO ]; then
                rc=0; git merge-base --is-ancestor "$head" "$R_HEAD" 2>/dev/null || rc=$?
                if [ "$rc" -eq 0 ]; then NOGO=$R_QID; elif [ "$rc" -ne 1 ]; then BAD="cannot tell whether the NO-GO of $R_QID at ${R_HEAD:0:8} comes after this head"; fi
            fi
        elif [ "$R_WORD" = GO ]; then BRANCH_GO=$R_QID
        else NOGO=$R_QID; fi
        [[ $R_AT < $NEWEST_AT ]] || NEWEST_AT=$R_AT # read-sink-ok: a string comparison of two time stamps, no file is read
    done 4<<< "$(awk -F'\t' -v b="$branch" '$1 == b' <<< "$BRANCH_FILES")"
}
nogo_why() {
    local f n cause="" c rc
    for f in "$V/$1"/*.md; do
        n=${f##*/}
        [ -f "$f" ] && load_record "$f" && [ "$R_WORD" = NO-GO ] || continue
        rc=0; [ "$R_HEAD" = "$2" ] || git merge-base --is-ancestor "$2" "$R_HEAD" 2>/dev/null || rc=$?
        [ "$rc" -eq 0 ] || continue
        c=$(go_nogo_cause "$SCOPE" "$1" "${n%.md}" < "$f")
        [ "$c" = defect ] && { cause=defect; break; }
        cause=$c
    done
    case "$cause" in
        "" | defect) printf 'NO-GO at or after this head, the owner owes a new one' ;;
        *) printf 'NO-GO at or after this head, cause %s: another judge may lift it, no new head is owed' "$cause" ;;
    esac
}
note_nogo() {
    case "$1" in
        0) return 0 ;;
        1) NOGO=${2#verdict }; NOGO=${NOGO%% *} ;;
        *) BAD=$2 ;;
    esac
    return 1
}
go_sh_would_name() {
    local q="$1" pr="$2" head="$3" real superseding out rc=0
    real=$(go_newest_real_go "$V/$q" "$head" "$SCOPE") || { note_nogo 2 "$real"; return; }
    [ -n "$real" ] || return 0
    superseding=$(go_supersede_of "$V/$q" "$head" "$SCOPE") || { note_nogo 2 "$superseding"; return; }
    out=$(GH=listed_title go_nogo_after "$V" "$pr" "$ANCHOR" "$head" "$superseding" "$SCOPE") || rc=$?
    note_nogo "$rc" "$out"
}
read_pr_answers() {
    local pr="$1" head="$2" branch="$3" qids q out rc=0 approvals="" f
    qids=$(go_pr_qids "$V" "$pr" "$head") || { BAD=$qids; return; }
    for q in $qids; do
        if out=$(GH=false go_trust_verdict "$ROOT" "$q" "$head" "$ANCHOR" "$pr" "" "$ANCHOR" 2>/dev/null); then  # swallow-ok: a failure is not approved, its reason is on stdout
            approvals="$approvals $q"
        else
            case "$out" in
                "no verdict under "* | *" names PR #"* | *" is NO-GO for head "*) ;;
                *) BAD="$q: $out" ;;
            esac
        fi
        for f in "$V/$q"/*.md; do
            if [ -f "$f" ] && load_record "$f" && [ "$R_HEAD" != "$head" ] && grep -qxF -e "pr: $pr" <<< "$R_HDR"; then keep_newest_older_answer; fi
        done
    done
    out=$(GH=listed_title go_head_nogo "$V" "$pr" "$ANCHOR" "$head" "$SCOPE") || rc=$?
    if note_nogo "$rc" "$out"; then
        for q in $approvals; do
            if go_sh_would_name "$q" "$pr" "$head"; then JUDGE_GO=$q NOGO=""; break; fi
        done
    fi
    read_branch_answers "$branch" "$head" "$pr"
}
running_judge() {
    local head="$1" qid at f answered
    while IFS=$'\t' read -r _ qid at <&5; do
        [ -n "$qid" ] || continue
        answered=0
        for f in "$V/$qid"/*.md; do
            if [ -f "$f" ] && load_record "$f" && [ "$R_HEAD" = "$head" ] && [[ $R_AT > $at ]]; then answered=1; fi
        done
        [ "$answered" -eq 1 ] || { jq -rn --arg q "$qid" --arg at "$at" '"judge \($q) started \((now - ($at | fromdate)) / 60 | floor) min ago"'; return; }
    done 5<<< "$(awk -F'\t' -v h="$head" '$1 == h' <<< "$JUDGES")"
}
open_hold() {
    local ticket="$1" pr="$2" why stop
    why=$(awk -F'\t' -v t="$ticket" '$2 == t { print $3; exit }' <<< "$HOLDS")
    if [ -z "$why" ] && [ -n "$pr" ] && stop=$(go_stop_file merge "pr-$pr"); then why="stop file $stop"; fi
    printf '%s' "$why"
}
act_from_go_sh_checks() {
    local pr="$1" head="$2" contract="$3" signed="$4" judged="$5" out rc=0 scratch trust=no
    local args=(--observe) override=""
    [ "$signed" != signed ] || override="go.sh signed this head, perhaps with --pred-override; "
    [ -z "$contract" ] || args=(--require-contract --contract "$contract")
    scratch=$(tmpdir) || { printf 'UNKNOWN\tno scratch folder for ready-check'; return; }
    out=$(GH_PR_SNAPSHOT_CACHE_DIR="$scratch/snapshot" READY_CHECK_FAIL_LEDGER="$scratch/ci-failures.jsonl" \
        bash "$HERE/ready-check.sh" "${args[@]}" "$pr" "$head" 2>&1 </dev/null) || rc=$?
    rm -rf "$scratch"
    if [ "$rc" -eq 1 ]; then printf 'WAIT\tready-check: %s' "$(grep -m1 '^\[FAIL\]' <<< "$out")"; return; fi
    if [ "$rc" -ne 0 ] || ! grep -qx 'READY-CHECK PASS' <<< "$out"; then printf 'UNKNOWN\tready-check gave no verdict: %s' "$(tail -n 1 <<< "$out")"; return; fi
    ! grep -qx 'TRUST-PATH: yes' <<< "$out" || trust=yes
    if [ "$trust" = yes ] && [ "$signed" = signed ] && [ "$judged" != yes ]; then printf 'WAIT\ttrust path, the GO names no judge'; return; fi
    out=$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 120} bash "$HERE/cr-disposition.sh" check "$pr" "$head" --trust-path "$trust" 2>&1 </dev/null) || rc=$?
    if [ "$rc" -eq 1 ]; then printf 'WAIT\topen finding: %s' "$(tail -n 1 <<< "$out")"; return; fi
    if [ "$rc" -ne 0 ]; then printf 'UNKNOWN\tthe findings could not be read: %s' "$(tail -n 1 <<< "$out")"; return; fi
    out=$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 120} bash "$HERE/chain-plan-core.sh" --pred-check "$pr" 2>&1 </dev/null) || rc=$?
    if [ "$rc" -eq 1 ] && grep -qE '^REFUSE-PAIR .* open$' <<< "$out"; then printf 'WAIT\t%spredecessor ticket: %s' "$override" "$(grep -m1 -E '^REFUSE-PAIR .* open$' <<< "$out")"; return; fi
    if [ "$rc" -ne 0 ]; then printf 'UNKNOWN\tthe predecessor ticket could not be read: %s' "$(tail -n 1 <<< "$out")"; return; fi
    if [ -n "$contract" ]; then printf 'MERGE\tgo.sh signed this head; ready-check, findings and predecessor pass now'
    else printf 'MERGE?\tready-check, findings and predecessor pass; not checked: contract, strength of the judge, check 26'; fi
}

scan_verdicts_once() {
    PR_QIDS=$(go_pr_qids "$V" "($(cut -f2 <<< "$OPEN" | paste -sd '|' -))" "($(cut -f5 <<< "$OPEN" | paste -sd '|' -))") || { V_WHY=$PR_QIDS; return; }
    local q
    PR_DIRS=()
    for q in $PR_QIDS; do PR_DIRS+=("$V/$q"); done
    go_pr_qids() {
        local files rc=0
        [ -n "$PR_QIDS" ] || return 0
        files=$(grep -rlE --include='*.md' -e "^pr: $2"$'\r'"?\$|for head \`$3\`" "${PR_DIRS[@]}" 2>/dev/null) || rc=$?  # swallow-ok: a status above 1 is refused on the next line
        [ "$rc" -le 1 ] || { printf 'cannot read the verdict directory %s\n' "$1"; return 2; }
        awk -v v="$1/" 'NF { q = substr($0, length(v) + 1); if (gsub("/", "/", q) == 1) { sub("/.*", "", q); print q } }' <<< "$files" | LC_ALL=C sort -u
    }
}
BRANCH_FILES="" REFS="" SINCE=""
if [ -z "$V_WHY" ] && [ -n "$DB" ]; then
    [ -z "$OPEN" ] || scan_verdicts_once
    branches=$(cut -f3 <<< "$OPEN" | sed 's/[][\.*^$+?(){}|]/\\&/g' | paste -sd '|' -)
    days=$(jq -rn --argjson n "$WINDOW_DAYS" '[range(0; $n + 1) as $d | now - $d * 86400 | strftime("%Y-%m-%d")] | join("|")')
    SINCE=$(jq -rn --argjson n "$WINDOW_DAYS" 'now - $n * 86400 | strftime("%Y-%m-%dT%H:%M:%SZ")')
    rc=0; files=$(grep -rlE --include='*.md' -e "^written-at: ($days)T|^branch: ($branches)\$" "$V" 2>/dev/null) || rc=$?  # swallow-ok: a status above 1 becomes V_WHY on the next line
    [ "$rc" -le 1 ] || V_WHY="cannot read every file in the verdict folder $V"
    # shellcheck disable=SC2016  # an awk program, not shell expansions
    BRANCH_FILES=$(tr '\n' '\0' <<< "$files" | xargs -0 awk '/^branch: / { print substr($0, 9) "\t" FILENAME }' /dev/null | sort -u)
    REFS=$(git for-each-ref --format='%(refname)%09%(objectname)' refs/heads refs/remotes/origin | sed -E 's,^refs/(heads|remotes/origin)/,,' | awk -F'\t' '!seen[$1]++')
fi
ticket_of() { grep -oiE '[a-z][a-z0-9]*-[0-9]+' <<< "$1" | head -n 1 | tr '[:lower:]' '[:upper:]'; }
forget_answers() { NEWEST_AT="" JUDGE_GO="" NOGO="" BAD="" BRANCH_GO="" OLD="" OLD_AT="" act="" why="" judge="-"; }

[ -n "$DB" ] || row UNKNOWN - - - - - - - "$DB_WHY"
while IFS=$'\t' read -r _ pr branch ticket head <&3; do
    [ -n "$pr" ] || continue
    IFS=$'\t' read -r _ live draft nwo ci _ <<< "$(awk -F'\t' -v p="$pr" '$1 == p' <<< "$CI")"
    hold=$(open_hold "$ticket" "$pr")
    forget_answers
    if [ -n "$V_WHY" ]; then BAD=$V_WHY; else read_pr_answers "$pr" "$head" "$branch"; fi
    if [ -n "$BAD" ]; then judge="?"; elif [ -n "$NOGO" ]; then judge="NO-GO $NOGO"; elif [ -n "$JUDGE_GO" ]; then judge="GO $JUDGE_GO"; elif [ -n "$BRANCH_GO" ]; then judge="branch GO $BRANCH_GO"; elif [ -n "$OLD" ]; then judge=$OLD; fi
    go="-" contract="" judged=""
    if [ -n "$ROOT" ] && { [ -e "$ROOT/.locks/go/$pr.$head" ] || [ -L "$ROOT/.locks/go/$pr.$head" ]; }; then
        if [ -n "${nwo:-}" ] && go_gate "$pr" "$head" "$ROOT" "$nwo" >/dev/null; then
            go=signed contract=$(go_gate_contract "$pr" "$head" "$ROOT" "$nwo")
            case "$contract" in yes | no) ;; *) contract="" ;; esac
            ! go_trust_gate "$pr" "$head" "$ROOT" "$nwo" >/dev/null || judged=yes
        else go="?"; fi
    fi
    asked="" asked_rc=0
    [ -n "$V_WHY" ] || asked=$(go_judge_pending "$ROOT/$SCOPE" "$pr" "$head" "$(date +%s)") || asked_rc=$?
    if [ -n "$asked" ] && [ "$asked_rc" -eq 0 ]; then asked=$(awk 'NR == 1 { printf "judge %s asked %d min ago", $1, $3 / 60 }' <<< "$asked"); fi
    if [ -z "$asked" ] && [ -n "$LAUNCH_WHY" ]; then asked=$LAUNCH_WHY asked_rc=2; fi
    [ -n "$asked" ] || [ -n "$V_WHY" ] || asked=$(running_judge "$head")
    if [ -n "$DB_WHY" ]; then act=UNKNOWN why=$DB_WHY
    elif [ -z "$live" ]; then act=UNKNOWN why="${GH_WHY:-GitHub does not list this PR as open}"
    elif [ "$live" != "$head" ]; then act=UNKNOWN why="GitHub shows head ${live:0:8}, the state database ${head:0:8}; the next feed run settles it"
    elif [ "$draft" != false ]; then act=WAIT why="draft"
    elif [ -n "$hold" ]; then act=WAIT why=$hold
    elif [ -n "$BAD" ]; then act=UNKNOWN why=$BAD
    elif [ -n "$NOGO" ]; then act=WAIT why=$(nogo_why "$NOGO" "$head")
    elif [ "$ci" = conflict ]; then act=WAIT why="conflicts with main, the owner owes a new head"
    elif [ "${ci%% *}" = red ]; then act=WAIT why="CI $ci"
    elif [ "$asked_rc" -ne 0 ]; then act=UNKNOWN why=$asked
    elif [ -n "$asked" ]; then act=WAIT why=$asked
    elif [ "$go" != signed ] && [ -z "$JUDGE_GO" ] && [ -n "$BRANCH_GO" ]; then act=JUDGE why="the GO of $BRANCH_GO names the branch, not the PR"
    elif [ "$go" != signed ] && [ -z "$JUDGE_GO" ] && [ -n "$OLD" ]; then act=NEW-HEAD why="the last answer is for an older head"
    elif [ "$go" != signed ] && [ -z "$JUDGE_GO" ]; then act=JUDGE why="no answer for this PR yet"
    elif [ "$ci" = none ] || [ "$ci" = running ] || [ "$ci" = behind ]; then act=WAIT why="CI $ci"
    elif [ "$ci" = blocked ]; then act=WAIT why="GitHub blocks the merge although the checks are green: open thread, approval or a required check that has not started"
    elif [ "$ci" != green ]; then act=UNKNOWN why="GitHub gives no merge state yet"
    elif [ "$go" = "?" ]; then act=UNKNOWN why="the GO file at this head does not verify"
    elif [ "$ticket" = - ]; then act=UNKNOWN why="no ticket in the branch name, so its holds cannot be looked up"
    elif [ "$READY" -eq 0 ]; then
        act="MERGE?" why="not checked: ready-check, findings, predecessor, contract, strength of the judge, check 26"
        [ -z "$contract" ] || why="go.sh signed this head; not read again: ready-check, findings, predecessor"
    else IFS=$'\t' read -r act why <<< "$(act_from_go_sh_checks "$pr" "$head" "$contract" "$go" "$judged")"; fi
    row "$act" "$ticket" "$pr" "$head" "$judge" "${ci:-?}" "${hold:+yes}" "$go" "$why"
done 3<<< "$OPEN"
while IFS=$'\t' read -r pr head _ _ ci branch _ <&3; do
    [ -n "$pr" ] || continue
    ! awk -F'\t' -v p="$pr" '$2 == p { f = 1 } END { exit !f }' <<< "$OPEN" || continue
    ticket=$(ticket_of "$branch")
    row UNKNOWN "$ticket" "$pr" "$head" - "$ci" - - "${DB_WHY:-open on GitHub, not in the state database yet; the next feed run settles it} ($branch)"
done 3<<< "$CI"

while IFS= read -r branch <&3; do
    [ -n "$branch" ] || continue
    ! awk -F'\t' -v b="$branch" '($1 == "open" || $1 == "gone") && $3 == b { f = 1 } END { exit !f }' <<< "$DB" || continue
    ! awk -F'\t' -v b="$branch" '$6 == b { f = 1 } END { exit !f }' <<< "$CI" || continue
    head=$(awk -F'\t' -v b="$branch" '$1 == b { print $2; exit }' <<< "$REFS")
    [ -n "$head" ] || continue
    ! git merge-base --is-ancestor "$head" refs/remotes/origin/main 2>/dev/null || continue
    forget_answers
    read_branch_answers "$branch" "$head"
    [ -n "$BAD" ] || [[ $NEWEST_AT > $SINCE ]] || continue
    ticket=$(ticket_of "$branch")
    hold=$(open_hold "$ticket" "")
    if [ -n "$BAD" ]; then judge="?"; elif [ -n "$NOGO" ]; then judge="NO-GO $NOGO"; elif [ -n "$BRANCH_GO" ]; then judge="GO $BRANCH_GO"; else judge=$OLD; fi
    if [ -n "$DB_WHY$GH_WHY" ]; then act=UNKNOWN why=${DB_WHY:-$GH_WHY}
    elif [ -n "$hold" ]; then act=WAIT why=$hold
    elif [ -n "$BAD" ]; then act=UNKNOWN why=$BAD
    elif [ -n "$NOGO" ]; then act=WAIT why=$(nogo_why "$NOGO" "$head")
    elif [ -n "$LAUNCH_WHY" ]; then act=UNKNOWN why=$LAUNCH_WHY
    elif asked=$(running_judge "$head") && [ -n "$asked" ]; then act=WAIT why=$asked
    elif [ -n "$BRANCH_GO" ]; then act=WAIT why="no PR yet"
    else act=NEW-HEAD why="the last answer is for an older head"; fi
    row "$act" "${ticket:--}" - "$head" "$judge" - "${hold:+yes}" - "$why ($branch)"
done 3<<< "$(cut -f1 <<< "$BRANCH_FILES" | sort -u)"

echo "# A VIEW, NO PERMISSION: only go.sh and merge-on-green.sh decide a merge. Reading began $MADE, the state database was read ${PR_AGE:-?} s before."
missing=0
for reason in "$DB_WHY" "$GH_WHY" "$V_WHY" "$LAUNCH_WHY"; do
    [ -z "$reason" ] || { echo "# MISSING: $reason"; missing=3; }
done
{
    printf 'act\tticket\tpr\thead\tjudge\tci\thold\tgo\treason\n'
    for act in MERGE 'MERGE?' JUDGE NEW-HEAD UNKNOWN WAIT; do
        awk -F'\t' -v OFS='\t' -v a="$act" '$1 == a { for (i = 1; i <= NF; i++) if ($i == "") $i = "-"; print }' <<< "$ROWS"
    done
} | if [ "$TSV" -eq 1 ]; then cat; else awk -F'\t' -v OFS='\t' 'NR > 1 { $4 = substr($4, 1, 10) } { print }' | column -t -s $'\t'; fi
exit "$missing"
