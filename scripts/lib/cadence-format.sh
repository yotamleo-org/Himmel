#!/usr/bin/env bash
# cadence-format.sh — shared runner-format version + staleness probe for
# generated cadence runners.
#

# shellcheck disable=SC2034  # consumed by sourcing scripts (pipeline-cadence/doctor/update)
CADENCE_RUNNER_FORMAT_VERSION=39

CADENCE_FORMAT_MARKER="himmel-cadence-runner-format:"

# shellcheck disable=SC2034  # consumed by cadence_runner_stamp callers/tests
CADENCE_RUNNER_BASENAMES="pipeline-harvest pipeline-synthesize pipeline-health qmd-reindex drift-fix fork-resync graphify-update-ggs upstream-watch doctor-cadence rollup-cadence steering-cull-cadence clip-relevance-cadence"

# shellcheck disable=SC2016  # single-quoted $log/$_rc are emitted literally for the runner's own /bin/sh
cadence_posix_worker_start() {
    printf '    _flow_run_id=$(%s --append-start %s "" "" "" "" %s "$log" "$$" 2>/dev/null) || _flow_run_id=\n' "$1" "$2" "$3"
}
# shellcheck disable=SC2016  # as above
cadence_posix_worker_end() {
    local q_flow_lib="$1" q_alert_lib="$2" flow="$3" ok="${4:-0}" skip="${5:-}" rc pat q_path
    pat=""
    for rc in $ok; do pat="$pat${pat:+|}$rc"; done
    printf '    case "$_rc" in\n'
    printf '        %s) _flow_outcome=complete ;;\n' "${pat:-0}"
    pat=""
    for rc in $skip; do pat="$pat${pat:+|}$rc"; done
    if [ -n "$pat" ]; then printf '        %s) _flow_outcome=skipped ;;\n' "$pat"; fi
    printf '        *) _flow_outcome=error ;;\n'
    printf '    esac\n'
    printf '    test "$_flow_run_id" != "" && %s --append-end %s "$_flow_run_id" "" "$_rc" "$_flow_outcome" "" "" >/dev/null 2>&1 || true\n' "$q_flow_lib" "$flow"
    printf '    case "$_flow_outcome" in\n'
    q_path=$(printf '%q' "$PATH")
    printf '        complete) PATH=%s %s clear %s || true ;;\n' "$q_path" "$q_alert_lib" "$flow"
    printf '        error) PATH=%s %s fail %s "rc-$_rc" "$log" || true ;;\n' "$q_path" "$q_alert_lib" "$flow"
    printf '    esac\n'
}

cadence_user_home() {
    printf '%s' "${HOME:-/tmp}"
}

# shellcheck disable=SC2016  # the runner's own $vars are emitted literally
cadence_oauth_token_lines() {
    local q_default
    q_default=$(printf '%q' "$(cadence_user_home)/.himmel/secrets/claude-oauth-token")
    printf '%s\n' '# cron cannot read the macOS Keychain login: load the OAuth token from its file'
    printf '%s\n' 'if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then'
    printf '    _tokf=${HIMMEL_CLAUDE_TOKEN_FILE:-%s}\n' "$q_default"
    printf '%s\n' '    if [ -f "$_tokf" ] && [ -r "$_tokf" ]; then'
    printf '%s\n' '        _tok=$(head -n 1 -- "$_tokf" 2>/dev/null | tr -d " \t\r\n") || _tok='
    printf '%s\n' '        if [ -n "$_tok" ]; then CLAUDE_CODE_OAUTH_TOKEN=$_tok; export CLAUDE_CODE_OAUTH_TOKEN; fi'
    printf '%s\n' '    fi'
    printf '%s\n' '    unset _tokf _tok'
    printf '%s\n' 'fi'
}

cadence_driftfix_idle() {
    local tab drift="" resync=""
    tab="$("${DRIFTFIX_CRONTAB:-crontab}" -l 2>&1)" || case "$tab" in *"no crontab for"*) tab="" ;; *) return 0 ;; esac
    tab="$(sed '/^[[:space:]]*#/d' <<< "$tab")"
    case "$tab" in *"# HIMMEL-DriftFix"*) drift=1 ;; esac
    case "$tab" in *"# HIMMEL-ForkResync"*) resync=1 ;; esac
    case "$drift:$resync" in
        1:) printf 'fork-resync' ;;
        :1) printf 'drift-fix' ;;
        :) printf 'drift-fix fork-resync' ;;
    esac
}

cadence_runner_stamp() {
    local dir="$1" skip="${2:-}" name f ver min=""
    for name in $CADENCE_RUNNER_BASENAMES; do
        case " $skip " in *" $name "*) continue ;; esac
        f="$dir/$name.sh"
        [ -f "$f" ] || continue
        ver="$(grep -oE "${CADENCE_FORMAT_MARKER}[[:space:]]*[0-9]+" "$f" 2>/dev/null \
            | head -1 | grep -oE '[0-9]+$' || true)"
        [ -n "$ver" ] || ver=0
        if [ -z "$min" ] || [ "$ver" -lt "$min" ]; then
            min="$ver"
        fi
    done
    [ -n "$min" ] || return 1
    printf '%s' "$min"
    return 0
}

cadence_prov_record() {
    local marker="$1" dir lib token u
    dir="$(dirname "${BASH_SOURCE[0]}")"
    lib="$dir/provenance.sh"
    [ -r "$lib" ] || return 0
    u=$(jq -nc --arg m "$marker" '{unit:$m, fields:{scheduler:"cron"}}' 2>/dev/null) || u=""
    # shellcheck source=scripts/lib/provenance.sh
    # shellcheck source=scripts/lib/provenance-identity.sh
    token=$( ( . "$lib" && . "$dir/provenance-identity.sh" && [ -n "$u" ] && prov_identity_live job "$u" ) 2>/dev/null )
    case "$token" in
        *[!0-9a-f]*) token="" ;;
        *) [ "${#token}" -eq 64 ] || token="" ;;
    esac
    if [ -n "$token" ]; then
        # shellcheck source=scripts/lib/provenance.sh
        if ! ( . "$lib" \
                && prov_record register job - --unit "$marker" --scope user --class code \
                    --writer cadence-arm --field 'scheduler="cron"' --field preexisted=false \
                    --post-text "$token" --field identity_v=1 ) >/dev/null 2>&1; then
            echo "WARN cadence: could not record provenance for $marker (uninstall will not remove it)" >&2
        fi
    else
        # shellcheck source=scripts/lib/provenance.sh
        if ! ( . "$lib" \
                && prov_record register job - --unit "$marker" --scope user --class code \
                    --writer cadence-arm --field 'scheduler="cron"' --field preexisted=false ) >/dev/null 2>&1; then
            echo "WARN cadence: could not record provenance for $marker (uninstall will not remove it)" >&2
        fi
    fi
    return 0
}
