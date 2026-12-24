# shellcheck shell=bash disable=SC2154 # the caller sets core_list, core_lib and jira_run

core_key() {
    local key="$1" out rc last verb ckey rest sline
    rc=0
    out=$(jira_run release core-check --paths "$core_paths" --key "$key" --core-paths "$core_list" --mirror "$core_mirror") || rc=$?
    last=$(printf '%s\n' "$out" | awk 'NF { l = $0 } END { print l }')
    if [ "$rc" -ne 0 ] || [ -z "$last" ]; then
        echo "FAIL unread (release core-check for $key exited $rc: ${last:-no output})"
        return 0
    fi
    read -r verb ckey rest <<< "$last"
    if [ "$ckey" != "$key" ]; then
        echo "FAIL unread (release core-check for $key answered: $last)"
        return 0
    fi
    case "$verb" in
        NOT-CORE) echo "PASS NOT-CORE" ;;
        BYPASS) echo "PASS BYPASS $key $rest" ;;
        BYPASS-NEEDS-SPEC) echo "FAIL $key BYPASS-NEEDS-SPEC has no signed spec ($rest)" ;;
        UNKNOWN) echo "FAIL unread ($key is not in the Jira mirror at $core_mirror: run jira mirror, then ready-check again)" ;;
        CORE)
            rc=0
            out=$(jira_run release spec-check --mirror "$core_mirror" "$key") || rc=$?
            sline=$(printf '%s\n' "$out" | grep -E "^(SPEC ok|SPEC-STALE|NO-SPEC|SPEC-NEEDS-OPERATOR|SPEC-SIGNER-UNKNOWN) $key( |\$)" | tail -n 1)
            case "$sline" in
                "SPEC ok $key"*)
                    if [ "$rc" -eq 0 ]; then echo "PASS $key signed spec"
                    else echo "FAIL unread (release spec-check for $key exited $rc: $sline)"; fi ;;
                "NO-SPEC $key"*|"SPEC-STALE $key"*) echo "FAIL $key $rest has no signed spec (${sline%% *})" ;;
                *) last=$(printf '%s\n' "$out" | awk 'NF { l = $0 } END { print l }')
                   echo "FAIL unread (release spec-check for $key exited $rc: ${sline:-${last:-no output}})" ;;
            esac ;;
        *) echo "FAIL unread (release core-check for $key answered: $last)" ;;
    esac
}

core_spec_lines() {
    local keys=$1 paths=$2 comma k line rc core_paths core_mirror
    if [ ! -f "$core_list" ]; then
        echo "FAIL unread (no core list at $core_list)"
    elif comma=$(grep -m 1 ',' <<< "$paths"); then
        echo "FAIL unread (a PR path holds a comma, which --paths cannot carry: $comma)"
    elif [ ! -f "$core_lib/jira-project.sh" ] || ! core_mirror=$(
        # shellcheck source=/dev/null
        . "$core_lib/jira-project.sh" && jira_mirror_dir) || [ -z "$core_mirror" ]; then
        echo "FAIL unread (cannot resolve the Jira mirror with $core_lib/jira-project.sh)"
    else
        core_paths=$(printf '%s\n' "$paths" | awk 'NF { printf "%s%s", s, $0; s = "," }')
        for k in $keys; do
            rc=0
            line=$(core_key "$k") || rc=$?
            case "$rc:$line" in
                *$'\n'*) line="" ;;
                "0:PASS "*|"0:FAIL "*) ;;
                *) line="" ;;
            esac
            printf '%s\n' "${line:-FAIL unread (no core result for $k)}"
        done
    fi
}
