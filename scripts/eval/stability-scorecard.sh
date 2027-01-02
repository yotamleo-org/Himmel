#!/usr/bin/env bash
# stability-scorecard.sh — append one stability row per UTC day to the scorecard TSV.
set -uo pipefail

TASK_NAME="HIMMEL-StabilityScorecard"
LEGACY_HEADER=$'date\tts_utc\tci_queue_p50_s\tci_queue_p90_s\tred_job_rate_pct\tred_main_count\tguard_denials_24h\tstuck_playbook_hits\tresidual_added_v113\tdeferred_escapes\tcancelled_runner_share_pct\tnote'
HEADER=$'date\tts_utc\tci_queue_p50_s\tci_queue_p90_s\tred_job_rate_pct\tred_main_count\tguard_denials_24h\tstuck_playbook_hits\tresidual_added_v113\tdeferred_escapes\tcancelled_runner_share_pct\tshipped_strict\tadmin_closes\tnote'
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCORECARD_REPO:-yotamleo/Himmel}"
VERSION="${SCORECARD_VERSION:-v1.1.3}"
read -ra CRONTAB_CMD <<< "${SCORECARD_CRONTAB:-crontab}"
[ "${#CRONTAB_CMD[@]}" -gt 0 ] || { echo "ERR scorecard: SCORECARD_CRONTAB names no command" >&2; exit 1; }
RUNNER_DIR="${SCORECARD_RUNNER_DIR:-${HOME:-}/.claude/stability-scorecard-cadence}"

# shellcheck source=../lib/gh-read.sh
. "$SCRIPT_DIR/../lib/gh-read.sh"
# shellcheck source=../lib/gh-quota.sh
. "$SCRIPT_DIR/../lib/gh-quota.sh"
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 1
# shellcheck source=../cadence-cron.sh
. "$SCRIPT_DIR/../cadence-cron.sh" || exit 1
# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 1

pool_wait() {
  local now t r best="" secs=60
  now=$(date +%s)
  for t in main read read2; do
    ghq_read "$t" core || continue
    ghq_low core || continue
    r="$GHQ_RESET"
    ghb_reset_sane "$r" && [ "$r" -gt "$now" ] || continue
    if [ -z "$best" ] || [ "$r" -lt "$best" ]; then best="$r"; fi
  done
  [ -z "$best" ] || secs=$((best - now + 2))
  echo "scorecard: GitHub read quota exhausted; waiting ${secs}s for the reset" >&2
  "${SCORECARD_SLEEP:-sleep}" "$secs"
}

gh_pool() {
  local rc waits=0
  while :; do
    gh_read "$@"; rc=$?
    [ "$rc" -eq 75 ] && [ "$waits" -lt 3 ] || return "$rc"
    waits=$((waits + 1))
    pool_wait
  done
}

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

tsv_path() {
    local lib root
    [ -z "${SCORECARD_TSV:-}" ] || { printf '%s' "$SCORECARD_TSV"; return 0; }
    lib="$(resolve_primary)/scripts/lib/handover-path.sh"
    # shellcheck disable=SC1090
    if [ -f "$lib" ]; then . "$lib"; root="$(handover_root)" || root=""; fi
    [ -n "${root:-}" ] || { echo "ERR scorecard: no handover root (set HANDOVER_DIR or SCORECARD_TSV)" >&2; return 1; }
    printf '%s/%s/himmel/specs/research/stability-scorecard.tsv' "$root" "${USER_SLUG:-${USER:-unknown}}"
}

main_keys() {
    local subjects
    git -C "$1" fetch -q origin main 2>/dev/null || return 1
    subjects="$(git -C "$1" log origin/main --since='30 days ago' --format=%s 2>/dev/null)" || return 1
    printf '%s\n' "$subjects" | grep -E '\(#[0-9]+\)$' | grep -oE 'HIMMEL-[0-9]+' | sort -u || true
}

src() { local v="$1"; shift; if [ -n "${!v:-}" ]; then bash -c "${!v} \"\$@\"" _ "$@"; else "$@"; fi; }
count_rows() {
    local out n
    out="$(src "$@" 2>/dev/null)" || return 1
    n="$(printf '%s\n' "$out" | grep -c . || true)"
    [ "$n" -lt 500 ] || return 1
    printf '%s\n' "$n"
}

cmd_run() {
    local date_arg="" tsv ts since ci q50 q90 share jobs fail pct red den resid esc escrows escnote bycls byp p n got bad=0 jira primary row locked all dn mk shipped admin
    while [ $# -gt 0 ]; do
        case "$1" in
            --date) [ $# -ge 2 ] || { echo "ERR scorecard: --date needs a value" >&2; return 64; }; date_arg="$2"; shift 2 ;;
            *) echo "ERR scorecard: unknown arg: $1" >&2; return 64 ;;
        esac
    done
    [[ -z "$date_arg" || "$date_arg" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "ERR scorecard: --date must be YYYY-MM-DD" >&2; return 64; }
    tsv="$(tsv_path)" || return 1
    ts="$(date -u +%FT%TZ)"
    date_arg="${date_arg:-${ts%%T*}}"
    if [ -f "$tsv" ]; then
        [ "$(head -n 1 "$tsv")" = "$HEADER" ] || [ "$(head -n 1 "$tsv")" = "$LEGACY_HEADER" ] || { echo "ERR scorecard: $tsv has a foreign header, refusing to append" >&2; return 1; }
        if grep -qx "$date_arg" < <(cut -f1 "$tsv"); then echo "scorecard: $date_arg already recorded"; return 0; fi
    fi
    since="$(date -u -d '24 hours ago' +%FT%TZ 2>/dev/null || date -u -v-24H +%FT%TZ 2>/dev/null)" \
        || { echo "ERR scorecard: cannot compute the 24h window start" >&2; return 1; }

    ci="$(src SCORECARD_CI_METRICS_CMD bash "$SCRIPT_DIR/ci-metrics.sh" --days 1 --top 1)" || ci=""
    q50="$(printf '%s\n' "$ci" | awk -F'|' '/^\| job queue wait p50/ { split($3, a, "/"); gsub(/ /, "", a[1]); print a[1] }')"
    q90="$(printf '%s\n' "$ci" | awk -F'|' '/^\| job queue wait p50/ { split($3, a, "/"); gsub(/ /, "", a[2]); print a[2] }')"
    share="$(printf '%s\n' "$ci" | awk -F'|' '/^\| cancelled share of runner-min/ { gsub(/[ %]/, "", $3); print $3 }')"
    jobs="$(printf '%s\n' "$ci" | awk -F'|' '/^\| CI \|/ { gsub(/ /, "", $4); print $4; exit }')"
    fail="$(printf '%s\n' "$ci" | awk -F'|' '/^\| CI \|/ { gsub(/ /, "", $6); print $6; exit }')"
    pct=""
    [[ "$jobs" =~ ^[0-9]+$ && "$fail" =~ ^[0-9]+$ && "$jobs" -gt 0 ]] && pct="$(awk -v f="$fail" -v j="$jobs" 'BEGIN { printf "%.2f", f * 100 / j }')"

    red="$(src SCORECARD_RED_MAIN_CMD gh_pool run list --repo "$REPO" --branch main --workflow CI --status failure --created ">=$since" --limit 100 --json databaseId --jq length 2>/dev/null)" || red=""
    [[ "$red" =~ ^[0-9]+$ && "$red" -ge 100 ]] && red=""

    den=""
    if [ -f "${SCORECARD_DENIALS_FILE:-${HOME:-}/.himmel/state/classifier-denials.jsonl}" ]; then
        den="$(jq -r --arg s "$since" 'select(.ts >= $s) | .ts' "${SCORECARD_DENIALS_FILE:-${HOME:-}/.himmel/state/classifier-denials.jsonl}" 2>/dev/null)" \
            && den="$(printf '%s' "$den" | grep -c . || true)" || den=""
    fi

    primary="$(resolve_primary)" || primary=""
    if [ -z "$primary" ]; then
        echo "ERR scorecard: cannot resolve the primary checkout, the Jira cells read unknown" >&2
        resid=""; esc=""; shipped=""; admin=""
    else
        jira=(node "$primary/scripts/jira/dist/index.js")
        resid="$(cd "$primary" && count_rows SCORECARD_JIRA_CMD env JIRA_PROJECT_KEY=HIMMEL "${jira[@]}" list --jql "project = HIMMEL AND fixVersion = \"$VERSION\" AND created >= -24h" --limit 500)" || resid=""
        escrows="$(cd "$primary" && src SCORECARD_JIRA_CMD env JIRA_PROJECT_KEY=HIMMEL "${jira[@]}" list --jql 'project = HIMMEL AND labels = deferred-escape' --labels --limit 500 2>/dev/null)" \
            && esc="$(printf '%s\n' "$escrows" | grep -c . || true)" && [ "$esc" -lt 500 ] || { esc=""; escrows=""; }
    fi

    escnote=""
    if [[ "$esc" =~ ^[0-9]+$ && "$esc" -gt 0 ]]; then
        bycls="$(printf '%s\n' "$escrows" | awk -F'\t' 'NF { n = split($5, l, ","); c = 0; for (i = 1; i <= n; i++) { gsub(/ /, "", l[i]); if (l[i] ~ /^class-/) { t[l[i]]++; c = 1 } } if (!c) t["unclassified"]++ }
            END { for (k in t) print t[k], k }' | sort -k1,1nr -k2 | awk '{ printf "%s%s=%s", (NR > 1 ? " " : ""), $2, $1 }')"
        byp=""; got=0
        for p in Highest High Medium Low Lowest; do
            n="$(cd "$primary" && count_rows SCORECARD_JIRA_CMD env JIRA_PROJECT_KEY=HIMMEL "${jira[@]}" list --jql "project = HIMMEL AND labels = deferred-escape AND priority = $p" --limit 500)" || { n=unknown; bad=1; got=""; }
            [ "$n" = 0 ] || byp="$byp${byp:+ }$p=$n"
            [ -z "$got" ] || got=$((got + n))
        done
        [[ -n "$got" && "$esc" -gt "$got" ]] && byp="$byp${byp:+ }unprioritized=$((esc - got))"
        escnote="; escapes by class: $bycls; by priority: $byp"
    fi

    if [ -n "$primary" ]; then
        all="$(cd "$primary" && count_rows SCORECARD_JIRA_CMD env JIRA_PROJECT_KEY=HIMMEL "${jira[@]}" list --jql 'project = HIMMEL AND resolved >= -24h' --limit 500)" || all=""
        shipped=""; admin=""
        if dn="$(cd "$primary" && src SCORECARD_JIRA_CMD env JIRA_PROJECT_KEY=HIMMEL "${jira[@]}" list --jql 'project = HIMMEL AND resolution = Done AND type != Epic AND resolved >= -24h' --limit 500 2>/dev/null)" \
            && [ "$(printf '%s\n' "$dn" | grep -c .)" -lt 500 ] && mk="$(src SCORECARD_MAIN_KEYS_CMD main_keys "$primary" 2>/dev/null)"; then
            shipped="$(comm -12 <(printf '%s\n' "$dn" | grep -oE '^HIMMEL-[0-9]+' | sort -u) <(printf '%s\n' "$mk" | sort -u) | grep -c . || true)"
            [[ "$all" =~ ^[0-9]+$ && "$shipped" =~ ^[0-9]+$ && "$all" -ge "$shipped" ]] && admin=$((all - shipped))
        fi
    fi

    for v in q50 q90 share pct red den resid esc shipped admin; do
        [[ "${!v}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { printf -v "$v" unknown; bad=1; }
    done
    row="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\tn/a\t%s\t%s\t%s\t%s\t%s\tdaily, 24h window ending %s%s' \
        "$date_arg" "$ts" "$q50" "$q90" "$pct" "$red" "$den" "$resid" "$esc" "$share" "$shipped" "$admin" "$ts" "$escnote")"
    mkdir -p "$(dirname "$tsv")" || return 1
    locked=0
    for _ in $(seq 1 30); do
        # prim-ok: the wait is bounded at 30 s and each early return releases it; with_lock waits unbounded and cannot return from this function
        if mkdir "$tsv.lock" 2>/dev/null && claim_file "$tsv.lock/owner"; then
            locked=1
            break
        elif [ "$?" -eq 2 ]; then
            rmdir "$tsv.lock" 2>/dev/null || true
        fi
        sleep 1
    done
    [ "$locked" -eq 1 ] || { echo "ERR scorecard: cannot take $tsv.lock" >&2; return 1; }
    if [ -f "$tsv" ] && grep -qx "$date_arg" < <(cut -f1 "$tsv"); then
        scorecard_unlock "$tsv.lock"; echo "scorecard: $date_arg already recorded"; return 0
    fi
    if [ -f "$tsv" ] && [ "$(head -n 1 "$tsv")" = "$LEGACY_HEADER" ]; then
        if ! { awk -F'\t' -v h="$HEADER" 'NR == 1 { print h; next } { for (i = 1; i <= 11; i++) printf "%s\t", $i; printf "n/a\tn/a\t%s\n", $12 }' "$tsv" >"$tsv.mig" \
            && mv -f "$tsv.mig" "$tsv"; }; then
            rm -f "$tsv.mig"; scorecard_unlock "$tsv.lock"; echo "ERR scorecard: cannot migrate $tsv to the shipped columns" >&2; return 1
        fi
    fi
    if ! { [ -f "$tsv" ] || printf '%s\n' "$HEADER" >"$tsv"; } || ! printf '%s\n' "$row" >>"$tsv"; then
        scorecard_unlock "$tsv.lock"; return 1
    fi
    scorecard_unlock "$tsv.lock"
    echo "scorecard: wrote $date_arg to $tsv"
    [ "$bad" -eq 0 ] || { echo "ERR scorecard: a source failed, its cell reads unknown" >&2; return 1; }
}

scorecard_unlock() {
    rm -f "$1/owner" && rmdir "$1"
}

cron_read() {
    CRON_TAB=""
    command -v "${CRONTAB_CMD[0]}" >/dev/null 2>&1 || return 0
    CRON_TAB="$(export LC_ALL=C; "${CRONTAB_CMD[@]}" -l 2>&1)" && return 0
    crontab_is_empty "$?" "$CRON_TAB" && { CRON_TAB=""; return 0; }
    echo "ERR scorecard: cannot read the crontab: $CRON_TAB" >&2; CRON_TAB=""; return 1
}
cron_edit() {
    local edit="$1" bin
    set -- "${CRONTAB_CMD[@]}"
    bin="$1"; shift
    crontab_locked_rmw "$bin" "$edit" "$@"
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" || true; }
cron_without() { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; }; }
already_armed() { echo "ERR scorecard: already armed: $TASK_NAME (use --force to replace)" >&2; return 3; }
arm_edit() {
    [ -z "$(cron_entry)" ] || [ "$force" -ne 0 ] || { already_armed; return; }
    cron_without
    printf '%s\n' "$entry"
}

cmd_arm() {
    local hour=6 minute=20 force=0 dry=0 root runner entry slug
    while [ $# -gt 0 ]; do
        case "$1" in
            --hour|--minute)
                [ $# -ge 2 ] || { echo "ERR scorecard: $1 needs a value" >&2; return 1; }
                case "$1" in --hour) hour="$2" ;; --minute) minute="$2" ;; esac
                shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR scorecard: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [[ "$hour" =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || { echo "ERR scorecard: --hour must be 0-23, got: $hour" >&2; return 1; }
    [[ "$minute" =~ ^([0-9]|[1-5][0-9])$ ]] || { echo "ERR scorecard: --minute must be 0-59, got: $minute" >&2; return 1; }
    slug="${USER_SLUG:-}"
    if [ -z "${HANDOVER_DIR:-}" ] || [ -z "$slug" ]; then
        echo "ERR scorecard: arm needs HANDOVER_DIR and USER_SLUG (the cron would write its row to the wrong TSV)" >&2
        return 1
    fi
    root="$(resolve_primary)" || { echo "ERR scorecard: cannot resolve the primary checkout" >&2; return 2; }
    cron_read || return 4
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        already_armed
        return
    fi
    runner="$RUNNER_DIR/stability-scorecard.sh"
    entry="$minute $hour * * * \"${runner//%/\\%}\" # $TASK_NAME"
    if [ "$dry" -eq 1 ]; then
        echo "DRY scorecard: would write $runner and install: $entry"
        return 0
    fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "${CRONTAB_CMD[0]}" stability-scorecard-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log must stay literal
    {
        printf '#!/usr/bin/env bash\n# stability-scorecard runner — generated by stability-scorecard.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'HANDOVER_DIR=%q\nexport HANDOVER_DIR\n' "$HANDOVER_DIR"
        printf 'USER_SLUG=%q\nexport USER_SLUG\n' "$slug"
        printf 'log=%q\n' "$RUNNER_DIR/stability-scorecard.log"
        printf '[ -f "$log" ] && [ "$(wc -c < "$log")" -gt 1000000 ] && mv -f "$log" "$log.prev"\n'
        printf '%q %q run >> "$log" 2>&1\n' "$(command -v bash)" "$root/scripts/eval/stability-scorecard.sh"
    } >"$runner" || { echo "ERR scorecard: cannot write the runner $runner" >&2; return 4; }
    chmod +x "$runner" || return 4
    cron_edit arm_edit || return
    echo "stability-scorecard ARMED: $hour:$minute daily — $runner (status: bash scripts/eval/stability-scorecard.sh status)"
}

cmd_status() {
    local entries entry
    cron_read || return 1
    entries="$(printf '%s\n' "$CRON_TAB" | cadence_live_entries "# $TASK_NAME")"
    entry=${entries%%$'\n'*}
    if [ -n "$entry" ]; then echo "ARMED      $TASK_NAME ($(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))"
    else echo "not armed  $TASK_NAME"; fi
}

cmd_disarm() {
    local dry=0
    [ "${1:-}" = "--dry-run" ] && dry=1
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "stability-scorecard: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY scorecard: would remove the $TASK_NAME crontab entry"; return 0; fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "${CRONTAB_CMD[0]}" stability-scorecard-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    cron_edit cron_without || return 4
    rm -f "$RUNNER_DIR/stability-scorecard.sh"
    echo "stability-scorecard: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run)
        python3 -I "$SCRIPT_DIR/review-record.py" update || echo "ERR scorecard: the record of review findings was not updated" >&2
        cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: stability-scorecard.sh <run|arm|status|disarm>" >&2; exit 64 ;;
esac
