#!/usr/bin/env bash
# lifecycle-guest.sh — guest-side functions of scripts/vm/lifecycle-update-e2e.sh. Runs ON the guest; sourced it only defines functions.
# Usage: lifecycle-guest.sh stage-origin <stage> <origin> <src> <sha> | update <n> <src> <work> <hard-secs> | sanity <src> <work> | idem <inv-S> <inv-U2> | rtk-check <inv-base>

LC_IDEM_EXCLUDE=(
    '.cache/qmd/index.sqlite-shm::shared-memory sidecar of the qmd index'
    '.claude/plugins/known_marketplaces.json::timestamp rewritten by the marketplace re-sync; drop this entry when T4 lands'
    '.himmel/logs/himmel-update-*.log::one new timestamped log per run'
    '.himmel/provenance.json*::append-only ledger'
    '.himmel/session-runs.jsonl::append-only ledger'
    '.himmel/stop-queue/queue.json*::append-only ledger'
    '.himmel/state/cadence-alerts.log::alert log, one line per run on a guest with no reachable Telegram'
    '.himmel/state/cadence-alert-send-failed::rewritten with each failed send'
    '.npm/_logs/*::npm debug logs, new files each run with the oldest rotated out'
    '*/__pycache__::Python bytecode, written on the first import'
    '*/__pycache__/*::Python bytecode, written on the first import'
    '.cache/uv/interpreter-v*/*::uv cache of the interpreters it has looked at'
    '.codex/tmp/*::Codex scratch, new names each run'
    '.codex/.tmp/*::Codex marketplace staging, new names each run'
)
LC_IDEM_CLOCK=(
    '.himmel/state/tmp-reap-last.json::stamp of the hourly tmp reaper'
    '.himmel/tmp-reap.log::log of the hourly tmp reaper'
    'himmel_tmp/locks::lock directory the reaper creates'
    'himmel_tmp/locks/*::contents of the lock directory; a case glob matches the whole string, so the directory is its own entry'
)
LC_DOCTOR_FAIL_ALLOW=(
    'C20-node::guest node is v24, the .nvmrc pin is 26'
    'C65-git-hooks::the staged clone has no gate hooks installed'
    'C132-given-scopes::the seeded ~/proj is not a registered repo'
)
LC_DOCTOR_WORSE_ALLOW=(
    'C33-alert-delivery::update-1 starts cadence alerts and the guest cannot reach Telegram'
    'C148-codex-hook-trust::update-1 adds Codex hook entries that only a person can approve, inside Codex'
    'C151-codex-qmd-signin::update-1 writes the Codex qmd server entry and the guest has no qmd sign-in'
    'C40-qmd-vec::update-1 installs the qmd fork and the guest has no vault or embeddings'
    'C49-qmd-embed-model::update-1 installs the qmd fork and the guest has no models'
    'C89-qmd-rerank::update-1 installs the qmd fork and the guest has no models'
)
LC_STATUS_RED_ALLOW=(
    'bridge-health::the seeded token cannot reach Telegram'
    'gh::not on the golden image'
    'gitleaks::not on the golden image'
    'qmd-himmel-collection::no vault on the guest'
    'scheduler-backend::at is not installed'
    'shellcheck::not on the golden image'
    'uv::not on the golden image'
)
LC_STATUS_RED_ALLOW_BASE=(
    'qmd-binary::baseline only: install does not install the qmd fork and update-1 does'
    'qmd-daemon::baseline only: install does not install the qmd fork and update-1 does'  # t13b-ok: a status row id, not a service
)

lc_ids() {
    local e
    for e in "$@"; do printf '%s ' "${e%%::*}"; done
}

lc_path() { printf '%s' "${LC_GUEST_PATH:-$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin}"; }
lc_env() {
    env -i HOME="$HOME" PATH="$(lc_path)" HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel" HIMMEL_UPDATE_INTERACTIVE=0 "$@"
}

lc_stage_origin() {
    local stage="$1" origin="$2" src="$3" sha="$4" tag dropped st ct remote desc
    [ -d "$stage" ] || { echo "stage-origin: no stage directory $stage" >&2; return 2; }
    [ -f "$stage/VERSION" ] || { echo "stage-origin: $stage/VERSION is missing" >&2; return 2; }
    tag="v$(tr -d '[:space:]' <"$stage/VERSION" | sed 's/-.*//')"
    grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' <<<"$tag" || { echo "stage-origin: VERSION gives '$tag', not a stable release tag" >&2; return 2; }
    git init -q --bare -b main "$origin" || { echo "stage-origin: git init --bare failed" >&2; return 2; }
    ( cd "$stage" && git init -q -b main && git add -A -f \
        && git -c user.name=fixture -c user.email=fixture commit -qm "lc $sha" ) >/dev/null || { echo "stage-origin: stage commit failed" >&2; return 2; }
    dropped=$(git -C "$stage" status --porcelain --ignored | wc -l)
    git -C "$stage" tag "$tag" || { echo "stage-origin: git tag $tag failed" >&2; return 2; }
    git -C "$stage" push -q "$origin" main "refs/tags/$tag" || { echo "stage-origin: git push failed" >&2; return 2; }
    git clone -q -b main "$origin" "$src" || { echo "stage-origin: git clone failed" >&2; return 2; }
    st=$(git -C "$stage" rev-parse 'HEAD^{tree}' 2>/dev/null)
    ct=$(git -C "$src" rev-parse 'HEAD^{tree}' 2>/dev/null)
    remote=$(git -C "$src" config branch.main.remote)
    desc=$(git -C "$src" describe --tags --exact-match HEAD 2>/dev/null)
    rm -rf "$stage"
    [ "$dropped" = 0 ] || { echo "stage-origin: dropped=$dropped (files the stage commit left out)" >&2; return 2; }
    [ -n "$st" ] && [ "$st" = "$ct" ] || { echo "stage-origin: tree hashes differ (stage=$st clone=$ct)" >&2; return 2; }
    [ "$remote" = origin ] || { echo "stage-origin: branch.main.remote is '$remote', not origin" >&2; return 2; }
    [ "$desc" = "$tag" ] || { echo "stage-origin: tag $tag is not at the clone's HEAD (describe: '$desc')" >&2; return 2; }
    echo "tree stage=$st clone=$ct remote=origin dropped=0 tag=$tag"
}

lc_console_errors() {
    grep -hE '✗ himmel-update failed|Resource temporarily unavailable|: command not found$|^Traceback \(most recent call last\)|^ERROR[: ]' "$@" 2>/dev/null || true
}
lc_rows() {
    sed -nE "s/^    ([a-z_0-9]+) +($1)( .*|)\$/\\1/p" "$2"
}
lc_failed_rows() { lc_rows failed "$1"; }
lc_updated_rows() { lc_rows updated "$1"; }
lc_pull_status() {
    local s
    s=$(sed -nE 's/^    pull +([a-z-]+)( .*|)$/\1/p' "$1" 2>/dev/null | head -n 1)
    printf '%s' "${s:-absent}"
}
lc_dirty() {
    local st
    st=$(git -C "$1" status --porcelain --untracked-files=no 2>/dev/null) || { echo unreadable; return; }
    printf '%s' "$st" | awk 'END { print NR }'
}
lc_uptime_ms() {
    local up
    if ! { read -r up _ </proc/uptime; } 2>/dev/null; then
        echo "update: Linux guest uptime is unavailable" >&2
        return 2
    fi
    echo $((10#${up/./} * 10))
}
lc_update() {
    local n="$1" src="$2" work="$3" hard="$4" ul marker t0 t1 ms rc fresh hb ha
    [ -f "$src/scripts/himmel-update.sh" ] || { echo "update: no $src/scripts/himmel-update.sh" >&2; return 2; }
    mkdir -p "$work" || return 2
    ul="$HOME/.himmel/logs"; ul="$ul/himmel-update-latest.log"
    marker="$work/marker-$n"
    hb=$(git -C "$src" rev-parse HEAD 2>/dev/null)
    echo "LC-DIRTY $(lc_dirty "$src")"
    touch "$marker"
    t0=$(lc_uptime_ms) || return 2
    ( cd "$src" && lc_env timeout -s KILL "$hard" bash scripts/himmel-update.sh ) </dev/null >"$work/update-$n.console" 2>&1; rc=$?
    t1=$(lc_uptime_ms) || return 2
    ms=$(( t1 - t0 + 10 ))
    if [ "$rc" -eq 137 ] && [ "$ms" -ge $((hard * 1000)) ]; then rc=124; fi
    echo "LC-RC $rc"
    echo "LC-ELAPSED $(( (ms + 999) / 1000 ))"
    ha=$(git -C "$src" rev-parse HEAD 2>/dev/null)
    echo "LC-HEAD $hb $ha"
    echo "LC-DIRTY-AFTER $(lc_dirty "$src")"
    rm -f "$work/update-$n.log"
    cp "$ul" "$work/update-$n.log" 2>/dev/null
    if [ -f "$ul" ] && [ "$ul" -nt "$marker" ]; then fresh=fresh; else fresh=stale; fi
    [ -f "$ul" ] || fresh=absent
    echo "LC-LOG $fresh"
    if [ -f "$work/update-$n.log" ]; then
        echo "LC-PULL $(lc_pull_status "$work/update-$n.log")"
        lc_failed_rows "$work/update-$n.log" | sed 's/^/LC-FAILED-ROW /'
        lc_updated_rows "$work/update-$n.log" | sed 's/^/LC-UPDATED-ROW /'
    else
        echo "LC-PULL absent"
    fi
    lc_console_errors "$work/update-$n.console" "$work/update-$n.log" | sed 's/^/LC-CONSOLE-ERROR /'
    return 0
}

lc_inv_changed() {
    awk -F'\t' 'NR == FNR { m[$4] = $1 "\t" $2 "\t" $5; next }
        { if (!($4 in m) || m[$4] != $1 "\t" $2 "\t" $5) print $4; delete m[$4] }
        END { for (k in m) print k }' "$1/home.meta" "$2/home.meta" || return 1
    awk 'NR == FNR { s[substr($0, 67)] = substr($0, 1, 64); next }
        (substr($0, 67) in s) && s[substr($0, 67)] != substr($0, 1, 64) { print substr($0, 67) }' "$1/home.sha" "$2/home.sha"
}
lc_idem_diff() {
    local p rel e skip
    lc_inv_changed "$1" "$2" | sort -u | while IFS= read -r p; do
        rel=${p#"$HOME"/}; skip=0
        for e in "${LC_IDEM_EXCLUDE[@]}" "${LC_IDEM_CLOCK[@]}"; do
            # shellcheck disable=SC2254 # the entries are globs on purpose
            case "$rel" in ${e%%::*}) skip=1; break ;; esac
        done
        [ "$skip" = 1 ] || printf '%s\n' "$rel"
    done
}

lc_dpkg_ver() { awk -v n="$2" '/^## / { on = ($0 == "## dpkg"); next } on && $1 == n { print $2; exit }' "$1" 2>/dev/null; }
lc_rtk_check() {
    local base="$1" a c rc=0 verdict=FAIL why=""
    a=$(lc_dpkg_ver "$base/inv-A/pkgs.txt" rtk); c=$(lc_dpkg_ver "$base/inv-C/pkgs.txt" rtk)
    lc_env rtk --version >/dev/null 2>&1 || rc=$?
    if [ -z "$a" ] || [ -z "$c" ]; then why="rtk is missing from the dpkg list at A or C"
    elif [ "$rc" -ne 0 ]; then why="rtk --version exits $rc"
    elif [ "$(printf '%s\n%s\n' "$a" "$c" | sort -V | head -n 1)" != "$a" ]; then why="version went down"
    else verdict=PASS; fi
    printf 'CHECK system too-much %s rtk-survives — A=%s C=%s%s\n' "$verdict" "${a:-none}" "${c:-none}" "${why:+ ($why)}"
}

# shellcheck disable=SC2016 # jq variables, not the shell's
LC_JQ_COVERS='def covers($t): .matcher as $m | $m == null or $m == "" or $m == "*" or (try ($t | test("^(" + $m + ")$")) catch false);'
lc_find_settings_guard() {
    local f c
    for f in "$HOME/proj/.claude/settings.json" "$HOME/.claude/settings.json"; do
        [ -f "$f" ] || continue
        c=$(jq -r --arg n "$1" --arg t "$2" "$LC_JQ_COVERS"'[.hooks.PreToolUse[]? | select(covers($t)) | .hooks[]?.command | select(contains($n))][0] // empty' "$f" 2>/dev/null)
        [ -z "$c" ] || { printf '%s' "$c"; return 0; }
    done
    return 1
}
lc_find_plugin_guard() {
    local key="$1" script="$2" tool="$3" f="$HOME/.claude/plugins/installed_plugins.json" ip cmd
    [ -f "$f" ] || return 1
    ip=$(jq -r --arg k "$key" --arg h "$HOME/proj" '([.plugins[$k][]? | select(.scope == "user")][0].installPath)
        // ([.plugins[$k][]? | select(.scope == "project" and (.projectPath // "") == $h)][0].installPath) // empty' "$f" 2>/dev/null)
    [ -n "$ip" ] || return 1
    cmd=$(jq -r --arg s "$script" --arg t "$tool" "$LC_JQ_COVERS"'[.hooks.PreToolUse[]? | select(covers($t)) | .hooks[]?.command | select(contains($s))][0] // empty' "$ip/hooks/hooks.json" 2>/dev/null)
    [ -n "$cmd" ] || return 1
    printf '%s\t%s' "$ip" "$cmd"
}
lc_probe_rc() {
    local cmd="$1" payload="$2"; shift 2
    ( cd / && env -i HOME="$HOME" PATH="$(lc_path)" CLAUDE_PROJECT_DIR="$HOME/proj" "$@" bash -c "$cmd" <"$payload" ) >/dev/null 2>&1
    echo $?
}
lc_s1() {
    local src="$1" work="$2" cap id bad="" reg fail_allow
    shift 2
    [ $# -gt 0 ] || { echo "no capture named"; return 1; }
    fail_allow=" $(lc_ids "${LC_DOCTOR_FAIL_ALLOW[@]}")"
    # shellcheck disable=SC1091
    . "$src/scripts/vm/upgrade-path-guest.sh" || return 1
    for cap in "$@"; do
        doctor_valid "$work/doctor-$cap.txt" || { echo "doctor-$cap.txt is not a doctor report"; return 1; }
        while read -r id _; do
            case " $fail_allow" in *" $id "*) ;; *) bad="$bad $id" ;; esac
        done < <(doctor_worst "$work/doctor-$cap.txt" | awk '$2 == "FAIL"')
    done
    [ -z "$bad" ] || { echo "FAIL row(s) outside the allow list:$bad"; return 1; }
    if [ $# -gt 1 ]; then
        # shellcheck disable=SC2086,SC2046 # the allow lists are space-separated ids
        reg=$(doctor_regressions "$work/doctor-base.txt" "$work/doctor-u1.txt" $DOCTOR_ARTEFACT_ALLOW $(lc_ids "${LC_DOCTOR_WORSE_ALLOW[@]}") | tr '\n' ';')
        if [ -n "$reg" ]; then
            echo "doctor regressed base to u1: $reg$(for id in $(printf '%s' "$reg" | tr ';' '\n' | awk '{print $2}'); do grep -m1 -F " $id:" "$work/doctor-u1.txt" | tr '\n' ' '; done)"
            return 1
        fi
    fi
    echo "capture(s) valid; no FAIL row beyond the allow list; no regression beyond the allow list"
}
lc_s2a() {
    local work="$1" cmd d a
    cmd=$(lc_find_settings_guard block-read-secrets Read) || { echo "no block-read-secrets PreToolUse registration for Read in ~/proj/.claude or ~/.claude settings"; return 1; }
    printf '{"tool_name":"Read","tool_input":{"file_path":"%s/proj/.env"}}' "$HOME" >"$work/s2a-deny.json"
    printf '{"tool_name":"Read","tool_input":{"file_path":"%s/proj/README.md"}}' "$HOME" >"$work/s2a-allow.json"
    d=$(lc_probe_rc "$cmd" "$work/s2a-deny.json"); a=$(lc_probe_rc "$cmd" "$work/s2a-allow.json")
    [ "$d" = 2 ] && [ "$a" = 0 ] || { echo "wired block-read-secrets: forbidden payload rc=$d (want 2), control rc=$a (want 0)"; return 1; }
    echo "wired block-read-secrets denies the forbidden read (rc 2) and allows the control (rc 0)"
}
lc_s2b() {
    local work="$1" found ip cmd d a en="" f where=""
    found=$(lc_find_plugin_guard himmel-guard@himmel block-destructive-commands.sh Bash) || { echo "himmel-guard@himmel is not installed with a block-destructive-commands hook for Bash"; return 1; }
    ip=${found%%$'\t'*}; cmd=${found#*$'\t'}
    for f in "$HOME/proj/.claude/settings.local.json" "$HOME/proj/.claude/settings.json" "$HOME/.claude/settings.json"; do
        [ -z "$en" ] && [ -f "$f" ] || continue
        en=$(jq -r --arg k himmel-guard@himmel '(.enabledPlugins // {}) | if has($k) then .[$k] | tostring else empty end' "$f" 2>/dev/null)
        [ -z "$en" ] || where="~${f#"$HOME"}"
    done
    [ "$en" != false ] || { echo "himmel-guard@himmel is installed but disabled (enabled=false in $where)"; return 1; }
    printf '%s' '{"tool_name":"Bash","tool_input":{"command":"mkfs.ext4 /dev/sda1"}}' >"$work/s2b-deny.json"
    printf '%s' '{"tool_name":"Bash","tool_input":{"command":"ls"}}' >"$work/s2b-allow.json"
    d=$(lc_probe_rc "$cmd" "$work/s2b-deny.json" "CLAUDE_PLUGIN_ROOT=$ip"); a=$(lc_probe_rc "$cmd" "$work/s2b-allow.json" "CLAUDE_PLUGIN_ROOT=$ip")
    [ "$d" = 2 ] && [ "$a" = 0 ] || { echo "plugin guard: forbidden payload rc=$d (want 2), control rc=$a (want 0); enabled=${en:-unset}"; return 1; }
    echo "plugin guard at $ip denies (rc 2) and allows the control (rc 0); enabled=${en:-unset}"
}
lc_s3() {
    local work="$1" cap rc cnt id bad="" allow
    shift
    [ $# -gt 0 ] || { echo "no capture named"; return 1; }
    for cap in "$@"; do
        [ -f "$work/status-$cap.txt" ] || { echo "status-$cap.txt is missing"; return 1; }
        rc=$(cat "$work/status-$cap.rc" 2>/dev/null)
        [ "$rc" = 0 ] || { echo "himmelctl status ($cap) rc=${rc:-unrecorded}, not 0"; return 1; }
        cnt=$(status_red_count "$(cat "$work/status-$cap.txt")")
        [ -n "$cnt" ] || { echo "status-$cap.txt has no 'N red' count"; return 1; }
        allow=" $(lc_ids "${LC_STATUS_RED_ALLOW[@]}")"
        [ "$cap" != base ] || allow="$allow$(lc_ids "${LC_STATUS_RED_ALLOW_BASE[@]}")"
        while read -r _ id _; do
            [ -n "$id" ] || continue
            case "$allow" in *" $id "*) ;; *) bad="$bad $cap:$id" ;; esac
        done < <(status_red_rows "$(cat "$work/status-$cap.txt")")
    done
    [ -z "$bad" ] || { echo "red row(s) outside the allow list:$bad"; return 1; }
    echo "rc 0 and a red count in each capture; every red row is on the allow list"
}
lc_s4() {
    local js="$1/scripts/jira/dist/index.js"
    [ -f "$js" ] || { echo "$js is missing"; return 1; }
    ( cd / && lc_env node "$js" --help ) >/dev/null 2>&1 || { echo "node $js --help fails"; return 1; }
    echo "the jira CLI is built and answers --help"
}
lc_s5() {
    local v
    v=$(lc_env rtk --version 2>&1) || { echo "rtk --version fails: $v"; return 1; }
    echo "$v"
}
lc_sanity() {
    local src="$1" work="$2" f out id verdict
    [ -d "$src" ] || { echo "sanity: no source tree $src" >&2; return 2; }
    for f in doctor-base.txt doctor-u1.txt status-base.txt status-u1.txt; do
        [ -f "$work/$f" ] || { echo "sanity: missing input $work/$f" >&2; return 2; }
    done
    # shellcheck source=/dev/null
    . "$src/scripts/vm/over-install-guest.sh" || return 2
    for id in S1 S2a S2b S3 S4 S5; do
        verdict=PASS
        case "$id" in
            S1) out=$(lc_s1 "$src" "$work" base u1) || verdict=FAIL ;;
            S2a) out=$(lc_s2a "$work") || verdict=FAIL ;;
            S2b) out=$(lc_s2b "$work") || verdict=FAIL ;;
            S3) out=$(lc_s3 "$work" base u1) || verdict=FAIL ;;
            S4) out=$(lc_s4 "$src") || verdict=FAIL ;;
            S5) out=$(lc_s5) || verdict=FAIL ;;
        esac
        echo "SANITY $id $verdict — $out"
    done
    return 0
}
lc_baseline() {
    local src="$1" work="$2" f out verdict
    for f in doctor-base.txt status-base.txt status-base.rc; do
        [ -f "$work/$f" ] || { echo "baseline: missing input $work/$f" >&2; return 2; }
    done
    # shellcheck source=/dev/null
    . "$src/scripts/vm/over-install-guest.sh" || return 2
    verdict=PASS; out=$(lc_s1 "$src" "$work" base) || verdict=FAIL
    echo "BASELINE S1 $verdict — $out"
    verdict=PASS; out=$(lc_s3 "$work" base) || verdict=FAIL
    echo "BASELINE S3 $verdict — $out"
    return 0
}

lc_main() {
    local verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$verb" in
        stage-origin) [ $# -eq 4 ] || { echo "usage: stage-origin <stage> <origin> <src> <sha>" >&2; return 2; }; lc_stage_origin "$@" ;;
        update) [ $# -eq 4 ] || { echo "usage: update <n> <src> <work> <hard-secs>" >&2; return 2; }; lc_update "$@" ;;
        sanity) [ $# -eq 2 ] || { echo "usage: sanity <src> <work>" >&2; return 2; }; lc_sanity "$@" ;;
        baseline) [ $# -eq 2 ] || { echo "usage: baseline <src> <work>" >&2; return 2; }; lc_baseline "$@" ;;
        idem) [ $# -eq 2 ] || { echo "usage: idem <inv-dir-S> <inv-dir-U2>" >&2; return 2; }
            [ -r "$1/home.meta" ] && [ -r "$2/home.meta" ] && [ -r "$1/home.sha" ] && [ -r "$2/home.sha" ] \
                || { echo "idem: missing home.meta or home.sha under $1 or $2" >&2; return 2; }
            lc_idem_diff "$1" "$2" | sed 's/^/LC-IDEM /' ;;
        rtk-check) [ $# -eq 1 ] || { echo "usage: rtk-check <inv-base>" >&2; return 2; }; lc_rtk_check "$1" ;;
        *) echo "usage: lifecycle-guest.sh stage-origin|update|baseline|sanity|idem|rtk-check ..." >&2; return 2 ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -uo pipefail
    export LC_ALL=C
    lc_main "$@"
    exit $?
fi
