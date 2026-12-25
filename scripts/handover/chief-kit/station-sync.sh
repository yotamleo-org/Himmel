#!/usr/bin/env bash
# scripts/handover/chief-kit/station-sync.sh - bring the station back to main
# after a merge. Maps the merged diff's paths to himmel-update.sh --only steps,
# runs them, then --versions; any component still behind is reported, and a
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh"
# shellcheck source=scripts/lib/flock.sh
. "$HERE/../../lib/flock.sh" || exit 2
# shellcheck source=scripts/lib/state-health.sh
. "$HERE/../../lib/state-health.sh"
# shellcheck source=scripts/lib/redact.sh
. "$HERE/../../lib/redact.sh" || exit 2
git_env_scrub
usage() { echo "usage: station-sync.sh --pr <n> | --files <file | -> | --heal --bucket <dir> --chief <name>" >&2; exit 2; }

PR=""; FILES=""; HEAL=""; BUCKET=""; CHIEF=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --heal) HEAL=1; shift ;;
        --pr|--files|--bucket|--chief) [ "$#" -ge 2 ] || usage
            case "$1" in --pr) PR="$2" ;; --files) FILES="$2" ;; --bucket) BUCKET="$2" ;; --chief) CHIEF="$2" ;; esac
            shift 2 ;;
        *) usage ;;
    esac
done
if [ -n "$HEAL" ]; then
    { [ -z "$PR" ] && [ -z "$FILES" ] && [ -n "$BUCKET" ] && [ -n "$CHIEF" ]; } || usage
else
    { [ -z "$BUCKET" ] && [ -z "$CHIEF" ]; } || usage
    { [ -n "$PR" ] && [ -z "$FILES" ]; } || { [ -z "$PR" ] && [ -n "$FILES" ]; } || usage
fi

PRIMARY="${SS_PRIMARY:-}"
if [ -z "$PRIMARY" ]; then
    common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    [ -n "$common" ] && PRIMARY="$(dirname "$common")"
fi
[ -n "$PRIMARY" ] || { echo "station-sync: cannot resolve the primary checkout" >&2; exit 2; }
if [ -n "${SS_UPDATE:-}" ]; then UPDATE=("$SS_UPDATE"); else UPDATE=(bash "$PRIMARY/scripts/himmel-update.sh"); fi
STATE="${SS_STATE:-$HOME/.himmel/state/station-sync.state}"
HEALTH_DIR="${SS_HEALTH_DIR:-$(dirname "$STATE")/health}"
HEALTH_REG="${SS_STATE_HEALTH_REGISTRY:-$HERE/../../lib/state-health-registry.tsv}"
TEMPLATE="$PRIMARY/templates/luna-second-brain"
if [ -n "${SS_UPGRADE:-}" ]; then UPGRADE=("$SS_UPGRADE"); else UPGRADE=(bash "$TEMPLATE/scripts/upgrade.sh"); fi

mkdir -p "$(dirname "$STATE")" 2>/dev/null
# prim-ok: a blocking lock held on fd 9 until the script exits; with_lock wraps one command
exec 9>"$STATE.lock"
# prim-ok: a heal only tries the lock; a sync in flight owns the state, so the heal skips
if [ -z "$HEAL" ]; then himmel_flock 9; elif ! himmel_flock -n 9; then echo "SKIP heal sync-running"; exit 0; fi
found=""; [ ! -f "$STATE" ] || found="$(cat "$STATE")"
owed_before=""
case ",${found#BEHIND:}," in
    *,bridge_restart-failed,*) owed_before="bridge_restart-failed" ;;
    *,bridge_restart-waiting,*) owed_before="bridge_restart-waiting" ;;
esac
stale_final() {
    local f="$1" s i
    while IFS=' ' read -r s i _; do
        [ "$s" = CRITICAL ] || continue
        case ",$f," in *",${i}_stale,"*) continue ;; esac
        case "$f" in ok) f="BEHIND:${i}_stale" ;; *) f="$f,${i}_stale" ;; esac
    done <<EOF
$2
EOF
    printf '%s\n' "$f"
}
strip_stale() {
    local s="$1" rest t out=""
    case "$s" in BEHIND:*) rest="${s#BEHIND:}" ;; *) printf '%s\n' "$s"; return ;; esac
    while [ -n "$rest" ]; do
        t="${rest%%,*}"
        case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
        case "$t" in *_stale) ;; *) out="${out:+$out,}$t" ;; esac
    done
    if [ -n "$out" ]; then printf 'BEHIND:%s\n' "$out"; else printf 'ok\n'; fi
}
publish_state() {
    local v="$1" h rest t
    if h="$(state_health_eval "$HEALTH_REG" "$HEALTH_DIR" 2>/dev/null)"; then # swallow-ok: a failed evaluation carries the markers the state was found with
        v="$(stale_final "$v" "$h")"
    else
        case "$found" in BEHIND:*) rest="${found#BEHIND:}" ;; *) rest="" ;; esac
        while [ -n "$rest" ]; do
            t="${rest%%,*}"
            case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
            case "$t" in *_stale) case ",$v," in *",$t,"*) ;; *) case "$v" in ok) v="BEHIND:$t" ;; *) v="$v,$t" ;; esac ;; esac ;; esac
        done
    fi
    mkdir -p "$(dirname "$STATE")" 2>/dev/null && printf '%s\n' "$v" | atomic_write "$STATE"
}
heal_want=""
if [ -n "$HEAL" ]; then
    cur=""; [ ! -f "$STATE" ] || cur="$(cat "$STATE")"
    heal_health="$(state_health_eval "$HEALTH_REG" "$HEALTH_DIR" 2>/dev/null)" || heal_health="" # swallow-ok: an unreadable registry promotes nothing, the state decides alone
    case "$heal_health" in
        *"CRITICAL usage "*) case "$cur" in BEHIND:*usage_stale*) ;; BEHIND:*) cur="$cur,usage_stale" ;; *) cur="BEHIND:usage_stale" ;; esac ;;
    esac
    case "$cur" in BEHIND:*) ;; *) echo "SKIP heal not-behind"; exit 0 ;; esac
    for comp in $(printf '%s' "${cur#BEHIND:}" | tr , ' '); do
        case "$comp" in
            plugins) step=marketplace ;;
            jira_cli|qmd_fork) step="$comp" ;;
            usage_stale) step=usage_compute ;;
            bypass_daemon-*) step=bypass_daemon ;; # t13b-ok: maps the marker to himmel-update's own step; nothing is started here
            *) continue ;;
        esac
        case " $heal_want " in *" $step "*) ;; *) heal_want="$heal_want $step" ;; esac
    done
    [ -n "$heal_want" ] || { echo "SKIP heal nothing-healable ${cur#BEHIND:}"; exit 0; }
    HEAL_STAMP="$(dirname "$STATE")/station-heal.ts"
    heal_now="${SS_HEAL_NOW:-$(date +%s)}"
    last=0; [ ! -f "$HEAL_STAMP" ] || last="$(cat "$HEAL_STAMP")"
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    if [ $((heal_now - last)) -lt "${SS_HEAL_WINDOW:-1800}" ]; then echo "SKIP heal backoff"; exit 0; fi
    echo "$heal_now" > "$HEAL_STAMP" 2>/dev/null || { echo "SKIP heal no-stamp"; exit 0; }
    echo "HEAL$heal_want"
fi
echo "SYNC start=$(date -u +%FT%TZ) pr=${PR:-none}${HEAL:+ heal}"
echo "BEHIND:pending" > "$STATE" 2>/dev/null

bypass_step() {
    local out rc
    BYPASS_MARK=""
    out="$("${UPDATE[@]}" --only bypass_daemon 2>&1)"; rc=$? # t13b-ok: asks himmel-update's own bypass step; the sync starts nothing itself
    echo "STEP bypass_daemon rc=$rc" # t13b-ok: prints the step's result line; nothing is started here
    printf '%s\n' "$out" | grep -E -m1 '^ +(restarted|inactive:|not-enabled:|failed:)'
    if [ "$rc" -ne 0 ]; then BYPASS_MARK="bypass_daemon-failed" # t13b-ok: names the marker for a step that failed; nothing is started here
    elif grep -qE '^ *inactive: ' <<< "$out"; then BYPASS_MARK="bypass_daemon-inactive" # t13b-ok: names the marker for a unit that is not running
    fi
}

CUI_PENDING="$HOME/.himmel/state/config-ui-rebuild-pending"
CUI_OWED="$HOME/.himmel/state/config-ui-restart-owed"
GH="${SS_GH:-$GH_READ_BIN}"
cui_waiting=""; cui_due=""; cui_keep=""; cui_ready=""
cui_query() (
    cd "$PRIMARY" && "$GH" pr view "$1" --json baseRefName,files,mergeCommit -q '"PR-MERGE \(.baseRefName) \(.mergeCommit.oid // "")", .files[].path' </dev/null
)
cui_why() { echo "SKIP config_ui $1: the Status page restart is owed (list: $CUI_OWED)"; }
cui_owe() {
    mkdir -p "${CUI_OWED%/*}" 2>/dev/null
    grep -qxF -- "$1" "$CUI_OWED" 2>/dev/null || printf '%s\n' "$1" >> "$CUI_OWED"
}
cui_held() {
    case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac
    git -C "$PRIMARY" merge-base --is-ancestor "$1" HEAD 2>/dev/null
}
cui_built() {
    local tree built
    [ ! -f "$CUI_PENDING" ] || return 1
    tree="$(git -C "$PRIMARY" rev-parse -q --verify HEAD:scripts/config-ui 2>/dev/null)" || return 1 # swallow-ok: no tree reads as not built, so the restart stays due
    built="$(cat "$HOME/.himmel/state/config-ui-built-tree" 2>/dev/null)" || return 1 # swallow-ok: no stamp reads as not built, so the restart stays due
    [ "$built" = "$tree" ]
}
cui_files_commit() (
    # shellcheck source=scripts/lib/portable-timeout.sh
    . "$HERE/../../lib/portable-timeout.sh"
    tip="$(GIT_TERMINAL_PROMPT=0 timeout 15 git -C "$PRIMARY" ls-remote --exit-code origin refs/heads/main 2>/dev/null)" || return 1 # swallow-ok: cui_check retains files and reports the missing commit
    printf '%s\n' "${tip%%[[:space:]]*}"
)
cui_check() {
    local line="$1" oid="$1" base="" ans
    case "$line" in
    files)
        oid="$(cui_files_commit)" || oid="" # swallow-ok: keep the notification until main answers
        [ -z "$oid" ] || line="$oid" ;;
    "pr "*)
        oid=""
        if ans="$(cui_query "${line#pr }")"; then
            read -r _ base oid <<< "${ans%%$'\n'*}"
            case "$base" in ''|main) ;; *) return 0 ;; esac
            grep -q '^scripts/config-ui/' <<< "$ans" || return 0
            [ -z "$oid" ] || line="$oid"
        fi ;;
    esac
    if cui_held "$oid"; then
        cui_built || { cui_due=1; cui_ready+="$line"$'\n'; }
        return 0
    fi
    cui_keep+="$line"$'\n'; cui_waiting=1
    if [ -n "$oid" ]; then cui_why "merge-not-in-checkout $oid"; else cui_why "merge-commit-not-known $line"; fi
}

if [ -n "$HEAL" ]; then paths=""
elif [ -n "$PR" ]; then
    paths="$(cui_query "$PR" 2>/dev/null)" \
        || { bypass_step
             if cui_owe "pr $PR"; then cui_why "merge-commit-not-known pr $PR"; else cui_why "mark-not-written"; fi
             mkdir -p "$(dirname "$STATE")" 2>/dev/null && echo "BEHIND:unverified${BYPASS_MARK:+,$BYPASS_MARK}${owed_before:+,$owed_before}" > "$STATE" 2>/dev/null
             echo "STATION=failed:gh-pr-view"; exit 0; }
elif [ "$FILES" = "-" ]; then paths="$(cat)"
else paths="$(cat "$FILES")" || usage
fi

want=""; bridge=""; cui=""; pr_base=""; pr_oid=""
case "$paths" in "PR-MERGE "*) read -r _ pr_base pr_oid <<< "${paths%%$'\n'*}"; paths="${paths#*$'\n'}" ;; esac
add() { case " $want " in *" $1 "*) ;; *) want="$want $1" ;; esac; }
[ -n "$HEAL" ] || add bypass_daemon # t13b-ok: every non-heal sync asks the existing step; it restarts only a stale unit
for step in $heal_want; do add "$step"; done
while IFS= read -r p; do
    case "$p" in
        marketplace/*) add marketplace ;;
        scripts/jira/*) add jira_cli ;;
        scripts/config-ui/*) cui=1 ;;
        scripts/lib/qmd-bin.sh) add qmd_fork ;;
        scripts/lib/graphify-bin.sh) add graphify ;;
        templates/luna-second-brain/*) add luna_template ;;
    esac
    case "$p" in
        scripts/telegram/*|scripts/lanes/*|scripts/lib/*) bridge=1 ;;
    esac
done <<EOF
$paths
EOF
case "$pr_base" in ''|main) ;; *) bridge="" ;; esac
if [ -n "$cui" ] && [ -n "$PR" ]; then
    if ! cui_held "$pr_oid"; then
        case "$pr_base" in
            ''|main) cui_owe "${pr_oid:-pr $PR}" || { cui_waiting=1; cui_why "mark-not-written"; } ;;
        esac
        cui=""
    elif cui_built; then cui=""
    fi
elif [ -n "$cui" ]; then
    if git -C "$PRIMARY" remote get-url origin >/dev/null 2>&1; then
        newest=files
    else
        newest="$(git -C "$PRIMARY" log -1 --format=%H origin/main -- scripts/config-ui 2>/dev/null)" || newest="" # swallow-ok: no answer keeps the step due
    fi
    if [ -n "$newest" ]; then
        if ! cui_owe "$newest"; then
            cui_check "$newest"
            [ -z "$cui_waiting" ] || cui_why "mark-not-written"
        fi
        cui=""
    fi
fi
cui_unread=""
if [ -f "$CUI_OWED" ] && [ ! -r "$CUI_OWED" ]; then
    cui_unread=1; cui_waiting=1; cui_why "list-unreadable"
elif [ -f "$CUI_OWED" ]; then
    while IFS= read -r owed_merge <&3; do
        [ -z "$owed_merge" ] || cui_check "$owed_merge"
    done 3< "$CUI_OWED"
fi
[ -z "$cui$cui_due" ] && [ ! -f "$CUI_PENDING" ] || add config_ui

local_template_diff() {
    local vault="${SS_VAULT:-${LUNA_VAULT_PATH:-}}"
    if [ -z "$vault" ] && . "$HERE/../../lib/load-dotenv.sh" 2>/dev/null; then
        vault="$(load_dotenv --no-env LUNA_VAULT_PATH && printf '%s' "${LUNA_VAULT_PATH:-}")"
    fi
    if [ -z "$vault" ] && [ -f "$PRIMARY/.env" ]; then
        vault="$(sed -n 's/^LUNA_VAULT_PATH=//p' "$PRIMARY/.env" | head -n 1 | tr -d "\"'")"
    fi
    [ -d "$vault" ] || { echo "(vault unresolved) the local-edit check did not run"; return 0; }
    local plan prc
    plan="$("${UPGRADE[@]}" --template-dir "$TEMPLATE" --vault-dir "$vault" --dry-run 2>&1)"; prc=$?
    if [ "$prc" -ne 0 ]; then echo "(upgrade.sh --dry-run) rc=$prc: the local-edit check did not run"; return 0; fi
    printf '%s\n' "$plan" | awk '
        /^  local edits withheld \(not overwritten\): / {
            if (rel != "" && !bad && !seen) print rel ": no hunk to read (snapshot baseline)"
            rel = $0; sub(/^  local edits withheld \(not overwritten\): /, "", rel); sub(/ \(backup:.*$/, "", rel)
            bad = 0; seen = 0; next
        }
        /^  could not verify local edits for / {
            if (rel != "" && !bad && !seen) print rel ": no hunk to read (snapshot baseline)"
            rel = $0; sub(/^  could not verify local edits for /, "", rel); sub(/ \(git show.*$/, "", rel)
            bad = 0; seen = 0; next
        }
        rel != "" && /^    [-+]/ && !/^    (\+\+\+|---)/ {
            seen = 1
            line = substr($0, 6); t = line; sub(/^[ \t]+/, "", t)
            if (!bad && t != "" && t !~ /^(#|\/\/|<!--|%%)/) { print rel ": " line; bad = 1 }
            next
        }
        END { if (rel != "" && !bad && !seen) print rel ": no hunk to read (snapshot baseline)" }
    '
}

refused=""; failed=""; heal_inactive=""
for step in bypass_daemon marketplace jira_cli config_ui qmd_fork graphify luna_template; do # t13b-ok: the bypass step runs first so slow steps never keep a stale launcher holding
    case " $want " in *" $step "*) ;; *) continue ;; esac
    if [ "$step" = bypass_daemon ]; then # t13b-ok: this branch runs the existing step through bypass_step
        bypass_step
        if [ -n "$HEAL" ] && [ "$BYPASS_MARK" = bypass_daemon-inactive ]; then heal_inactive="$BYPASS_MARK" # t13b-ok: holds the marker for the state; nothing is started here
        elif [ -n "$BYPASS_MARK" ]; then failed="${failed:+$failed,}$BYPASS_MARK"
        fi
        continue
    fi
    if [ "$step" = luna_template ]; then
        diffs="$(local_template_diff)"
        if [ -n "$diffs" ]; then
            while IFS= read -r d; do echo "LOCAL-DIFF luna_template $d"; done <<EOF
$diffs
EOF
            refused="luna_template"
            continue
        fi
    fi
    step_out="$("${UPDATE[@]}" --only "$step" 2>&1)"; rc=$?
    echo "STEP $step rc=$rc"
    if [ "$rc" -ne 0 ]; then
        failed="${failed:+$failed,}$step-failed"
        { printf '%s\n' "$step_out" | sed '/update chain status/,$d' | tail -n 5
          printf '%s\n' "$step_out" | grep -E '^ +[a-z_]+ +failed '; } | sed "s/^/    $step: /"
    fi
done

case ",$failed," in *",config_ui-failed,"*) cui_keep+="$cui_ready" ;; esac
if [ -n "$cui_unread" ]; then :
elif [ -n "$cui_keep" ]; then printf '%s' "$cui_keep" | atomic_write "$CUI_OWED"
else rm -f "$CUI_OWED"; fi

BRIDGE_UNIT="telegram-bridge.service"
BRIDGE_STAMP="$(dirname "$STATE")/bridge-restart.ts"
BRIDGE_REC="$(dirname "$STATE")/bridge-restart.sha"
SC="${SS_SYSTEMCTL:-systemctl}"
bridge_diff() { git -C "$PRIMARY" diff --quiet "$1" "$2" -- scripts/telegram scripts/lanes scripts/lib 2>/dev/null; }
bridge_upstream() {
    local om rc
    om="$(git -C "$PRIMARY" rev-parse -q --verify 'origin/main^{commit}' 2>/dev/null)" || return 2 # swallow-ok: rc 2 is reported as git-unanswered and keeps the restart owed
    git -C "$PRIMARY" merge-base --is-ancestor "$om" "$2" 2>/dev/null; rc=$?
    case "$rc" in 0) return 0 ;; 1) ;; *) return 2 ;; esac
    bridge_diff "$1" "$om"; rc=$?
    [ "$rc" != 1 ] || awaited="$om"
    case "$rc" in 0|1) return "$rc" ;; *) return 2 ;; esac
}
bridge_here() { git -C "$PRIMARY" merge-base --is-ancestor "$1" "$head" 2>/dev/null; }
bridge_owed=""
if ! command -v "$SC" >/dev/null 2>&1; then echo "SKIP bridge_restart no-systemctl"
elif ! enabled="$("$SC" --user is-enabled "$BRIDGE_UNIT" 2>/dev/null)"; then # swallow-ok: no answer at all (no user bus) keeps an owed restart owed
    echo "SKIP bridge_restart unit-not-enabled"
    [ -n "$enabled" ] || bridge_owed="$owed_before"
else
    head="$(git -C "$PRIMARY" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || head="" # swallow-ok: an empty head holds the restart as git-unanswered
    rec=""; mono=""; awaited=""
    { IFS= read -r rec; IFS= read -r mono; IFS= read -r awaited; } 2>/dev/null < "$BRIDGE_REC" # swallow-ok: no record reads as no remembered commit
    case "$rec" in ''|*[!0-9a-f]*) rec="" ;; esac
    [ -z "$rec" ] || git -C "$PRIMARY" cat-file -e "$rec^{commit}" 2>/dev/null || rec=""
    [ -n "$rec" ] || mono=""
    due=""; hold=""
    if [ -z "$head" ]; then hold="git-unanswered"
    elif [ -n "$rec" ]; then
        bridge_diff "$rec" "$head"; rc=$?
        case "$rc" in 0) ;; 1) due=1 ;; *) hold="git-unanswered" ;; esac
    elif [ -n "$bridge$owed_before" ]; then due=1
    fi
    if [ -z "$hold" ] && [ -n "$PR" ] && [ -n "$bridge" ] && ! bridge_here "${pr_oid:-unnamed}"; then
        hold="merge-not-in-checkout"; awaited="${pr_oid:-unnamed}"
    fi
    if [ -z "$hold" ] && { { [ -n "$rec" ] && [ -z "$due" ]; } || { [ -z "$rec" ] && [ -n "$due" ]; }; }; then
        bridge_upstream "${rec:-$head}" "$head"; rc=$?
        case "$rc" in 0) ;; 1) hold="merge-not-in-checkout" ;; *) hold="git-unanswered" ;; esac
    fi
    if [ -z "$head" ] || bridge_here "${awaited:-$head}"; then awaited=""; fi
    if [ "$hold" = merge-not-in-checkout ]; then printf '%s\n%s\n%s\n' "${rec:-$head}" "$mono" "$awaited" | atomic_write "$BRIDGE_REC"; fi
    if [ -z "$hold" ] && [ -z "$due" ] && [ -n "$awaited" ]; then hold="merge-not-in-checkout"; fi
    [ -n "$hold" ] || [ -z "$due" ] || [ -z "$HEAL" ] || hold="heal-never-restarts"
    if [ -n "$hold" ]; then echo "SKIP bridge_restart $hold"; bridge_owed="bridge_restart-waiting"
    elif [ -z "$due" ]; then
        if [ -n "$rec" ]; then echo "SKIP bridge_restart no-bridge-change"; else echo "SKIP bridge_restart no-bridge-path"; fi
    else
        now="$(date +%s)"
        last="$(cat "$BRIDGE_STAMP" 2>/dev/null)"  # swallow-ok: no stamp yet means never restarted; the case below reads empty as 0
        case "$last" in ''|*[!0-9]*) last=0 ;; esac
        if [ $((now - 10#$last)) -lt 600 ]; then echo "SKIP bridge_restart debounce"; bridge_owed="bridge_restart-waiting"
        else
            "$SC" --user restart "$BRIDGE_UNIT" >/dev/null 2>&1; rc=$?
            echo "STEP bridge_restart rc=$rc"
            if [ "$rc" -eq 0 ]; then
                echo "$now" > "$BRIDGE_STAMP" 2>/dev/null
                mono="$("$SC" --user show "$BRIDGE_UNIT" -p ActiveEnterTimestampMonotonic --value 2>/dev/null)" || mono="" # swallow-ok: without it the doctor judges by time
                [ "$awaited" != unnamed ] || awaited=""
                bridge_upstream "$head" "$head" || bridge_owed="bridge_restart-waiting"
                [ -z "$awaited" ] || bridge_owed="bridge_restart-waiting"
                printf '%s\n%s\n%s\n' "$head" "$mono" "$awaited" | atomic_write "$BRIDGE_REC"
            else failed="${failed:+$failed,}bridge_restart-failed"; fi
        fi
    fi
    if [ -n "$HEAL" ] && [ -n "$owed_before" ]; then bridge_owed="$owed_before"; fi
fi

clone="${SS_QMD_CLONE:-$HOME/.himmel/qmd-fork}"
if [ -e "$clone/.git" ]; then
    git -C "$clone" status --porcelain --untracked-files=no 2>/dev/null | while IFS= read -r l; do
        echo "LOCAL-DIFF qmd_fork ${l#???}"
    done
fi

vers="$("${UPDATE[@]}" --versions 2>/dev/null)"; vrc=$?
behind="$(printf '%s\n' "$vers" | awk '$2 == "behind" { print $1 }' | paste -sd, -)"
if [ "$vrc" -gt 1 ] || ! printf '%s\n' "$vers" | grep -qE '^ +[a-z_-]+ +(current|behind|unknown|info) '; then
    behind="${behind:+$behind,}unverified"
fi
if [ -f "$CUI_PENDING" ]; then case ",$failed," in *",config_ui-failed,"*) ;; *) failed="${failed:+$failed,}config_ui-failed" ;; esac; fi
[ -z "$failed" ] || behind="${behind:+$behind,}$failed"
[ -z "$cui_waiting" ] || behind="${behind:+$behind,}config_ui-waiting"
[ -z "$heal_inactive" ] || behind="${behind:+$behind,}$heal_inactive"
[ -z "$bridge_owed" ] || case ",$behind," in *",$bridge_owed,"*) ;; *) behind="${behind:+$behind,}$bridge_owed" ;; esac
[ -z "$refused" ] || case ",$behind," in *",$refused,"*) ;; *) behind="${behind:+$behind,}$refused" ;; esac

if [ -n "$HEAL" ] && [ -n "$failed" ]; then
    oid="$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' "station-heal:$((heal_now / 86400)):$failed")"
    if owed="$(bash "$HERE/owe.sh" add --bucket "$BUCKET" --chief "$CHIEF" --kind step --identity "$oid" \
        --text "station heal: himmel-update --only failed for $failed and the station reads BEHIND:$behind; run bash scripts/himmel-update.sh --only <step> by hand" 2>&1)"; then
        echo "OWED station-heal $owed"
    else echo "OWED-FAILED station-heal $owed"; fi
fi

if [ -n "$behind" ]; then val="BEHIND:$behind"; echo "STATION=BEHIND:$behind"
else val="ok"; echo "STATION=OK"
fi
publish_state "$val"
case " $heal_want " in
    *" usage_compute "*) ;;
    *) if [ -n "$HEAL" ]; then exit 0; fi ;;
esac

release_sync_lock() { exec 9>&-; }
USAGE_TERM_TIMEOUT_SECONDS=180
USAGE_BUDGET_SECONDS=120
release_sync_lock
USAGE_STORE="${HIMMEL_USAGE_STORE:-$HOME/.himmel/state/usage}"
USAGE_DIAG="${SS_USAGE_DIAG_DIR:-$USAGE_STORE}"
usage_alert() {
    local rc="$1" err="$2" n=0 stale="" now mt lw yday
    now="${SS_USAGE_NOW:-$(date +%s)}"
    mkdir -p "$USAGE_DIAG" 2>/dev/null || { echo "WARN usage_store diagnostics dir not writable"; return 0; }
    if [ "$rc" -eq 0 ]; then
        rm -f "$USAGE_DIAG/sync-failures" "$USAGE_DIAG/last-failure.txt"
    else
        [ ! -f "$USAGE_DIAG/sync-failures" ] || n="$(cat "$USAGE_DIAG/sync-failures" 2>/dev/null)" # swallow-ok: an unreadable counter restarts the count at one
        case "$n" in ''|*[!0-9]*) n=0 ;; esac
        n=$((n + 1))
        printf '%s\n' "$n" > "$USAGE_DIAG/sync-failures"
        { printf 'ts=%s rc=%s\n' "$now" "$rc"
          redact "$err" | tr -c 'A-Za-z0-9 ._:=/\n-' ' ' | tail -c 600
        } > "$USAGE_DIAG/last-failure.txt" 2>/dev/null
    fi
    mt="$(_sh_mtime "$USAGE_STORE/records.jsonl")"
    if [ -n "$mt" ] && [ $((now - mt)) -gt 86400 ]; then stale="records_age=$((now - mt))s"; fi
    if [ -f "$USAGE_STORE/build-checkpoint.json" ]; then
        lw="$(jq -r '.last_window // empty' "$USAGE_STORE/build-checkpoint.json" 2>/dev/null)" || lw="" # swallow-ok: an unreadable checkpoint is judged by records age alone
        yday="$(date -u -d "@$((now - 86400))" +%F 2>/dev/null || date -u -r "$((now - 86400))" +%F)" # gnu-ok: BSD date -r is the fallback; swallow-ok: GNU date failing selects the BSD form
        case "$lw" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) if [ "$lw" \< "$yday" ]; then stale="${stale:+$stale,}last_window=$lw"; fi ;; esac
    fi
    [ "$n" -ge 2 ] || [ -n "$stale" ] || return 0
    echo "ALERT usage_store stale=${stale:-no} consecutive_failures=$n last_rc=$rc diag=$USAGE_DIAG/last-failure.txt"
}
if [ -n "${SS_USAGE_COMPUTE:-}" ]; then USAGE=("$SS_USAGE_COMPUTE"); else USAGE=(bash "$PRIMARY/scripts/usage/usage-compute.sh"); fi
TO="${SS_TIMEOUT:-timeout}"
if ! command -v "$TO" >/dev/null 2>&1; then echo "SKIP usage_compute no-timeout"; state_health_skip "$HEALTH_DIR" usage || echo "WARN usage_compute skip not recorded"
elif [ -d "$USAGE_STORE/.lock" ]; then echo "SKIP usage_compute store-locked"; state_health_skip "$HEALTH_DIR" usage || echo "WARN usage_compute skip not recorded"
else
    usage_err="$( (cd "$PRIMARY" && "$TO" "$USAGE_TERM_TIMEOUT_SECONDS" "${USAGE[@]}" --budget-seconds "$USAGE_BUDGET_SECONDS" >/dev/null) 2>&1 )"; rc=$?
    echo "STEP usage_compute rc=$rc"
    state_health_record "$HEALTH_DIR" usage "$rc" "$usage_err" || echo "WARN usage_compute health record not written"
    usage_alert "$rc" "$usage_err"
fi
health="$(state_health_eval "$HEALTH_REG" "$HEALTH_DIR" 2>/dev/null)" || health="" # swallow-ok: an unreadable registry leaves the state as the sync wrote it
while IFS=' ' read -r h_sev h_id h_why; do
    case "$h_sev" in CRITICAL|WARN) echo "HEALTH $h_sev $h_id $h_why" ;; esac
done <<EOF
$health
EOF
base="$(strip_stale "$val")"
# prim-ok: one bounded lock for a compare-and-set of the state file; a newer sync keeps what it wrote
exec 9>"$STATE.lock"
# prim-ok: the compare-and-set below runs only once this bounded lock is held
if himmel_flock -w 10 9; then
    cur_state=""; [ ! -f "$STATE" ] || cur_state="$(cat "$STATE")"
    if [ "$(strip_stale "$cur_state")" = "$base" ]; then
        if health="$(state_health_eval "$HEALTH_REG" "$HEALTH_DIR" 2>/dev/null)"; then # swallow-ok: a failed evaluation publishes nothing and leaves the state as found
            final="$(stale_final "$base" "$health")"
            [ "$final" = "$cur_state" ] || printf '%s\n' "$final" | atomic_write "$STATE"
        fi
    fi
fi
exit 0
