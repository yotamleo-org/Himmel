# shellcheck shell=bash

_CORE_SPEC_LIB=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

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

core_spec_default() {
    local seconds=$1 out branch commit ref
    # shellcheck source=/dev/null
    if ! { . "$_CORE_SPEC_LIB/pr-head-reviewed.sh" && . "$_CORE_SPEC_LIB/review-default-base.sh" &&
        . "$_CORE_SPEC_LIB/portable-timeout.sh"; }; then
        echo "FAIL unread (cannot load the helpers in $_CORE_SPEC_LIB)"
        return 0
    fi
    if pr_registered_adapter .; then echo "SKIP registered adopter"; return 0; fi
    if ! out=$(GIT_TERMINAL_PROMPT=0 timeout -k 5 "$seconds" git ls-remote --symref origin HEAD); then
        echo "FAIL unread (cannot read origin's default branch)"
        return 0
    fi
    branch=$(printf '%s\n' "$out" | sed -n 's|^ref: refs/heads/\(.*\)	HEAD$|\1|p')
    commit=$(printf '%s\n' "$out" | awk '$1 != "ref:" && $2 == "HEAD" { print $1; exit }')
    if [ -z "$branch" ] || [ -z "$commit" ] || ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
        echo "FAIL unread (origin names no default branch)"
        return 0
    fi
    if ! ref=$(cr_default_base_ref); then
        echo "FAIL unread (origin's default branch is $branch, and this clone has no ref for it)"
    elif [ "$ref" != "refs/remotes/origin/$branch" ]; then
        echo "FAIL unread (origin's default branch is $branch, this clone names ${ref#refs/remotes/origin/})"
    else
        echo "DEFAULT $branch $commit"
    fi
}

core_spec_rules() {
    local list kit
    if ! list=$(git ls-tree --full-tree "$1" -- scripts/ci/core-paths.txt); then
        echo "FAIL unread (cannot read the tree of $1)"
    elif [ -n "$list" ]; then
        echo RULES
    elif ! kit=$(git ls-tree --full-tree "$1" -- scripts/handover/chief-kit/ready-check.sh); then
        echo "FAIL unread (cannot read the tree of $1)"
    elif [ -n "$kit" ]; then
        echo "FAIL unread (the default branch has ready-check.sh but no scripts/ci/core-paths.txt)"
    else
        echo "SKIP no core list"
    fi
}

core_spec_gate_range() (
    title=$1 default=$2 base=$3 paths="" hint=""
    # shellcheck source=/dev/null
    if ! { . "$_CORE_SPEC_LIB/prim.sh" && . "$_CORE_SPEC_LIB/ticket-status.sh" &&
        . "$_CORE_SPEC_LIB/jira-cli-path.sh"; }; then
        echo "FAIL unread (cannot load the helpers in $_CORE_SPEC_LIB)"; exit 1
    fi
    scratch=$(tmpdir) || { echo "FAIL unread (no scratch directory)"; exit 1; }
    trap 'rm -rf "$scratch"' EXIT
    core_list=$scratch/core-paths.txt
    git cat-file blob "$default:scripts/ci/core-paths.txt" > "$core_list" ||
        { echo "FAIL unread (cannot read scripts/ci/core-paths.txt at $default)"; exit 1; }
    keys=$(ticket_keys_from_title "$(printf '%s\n' "$title" | head -n 1)") ||
        { echo "FAIL no ticket key in the title"; exit 1; }
    top=$(git rev-parse --show-toplevel) || { echo "FAIL unread (not in a work tree)"; exit 1; }
    if ! mb=$(git merge-base "$base" HEAD); then
        [ "$(git rev-parse --is-shallow-repository)" != true ] || hint=": run git fetch --unshallow origin"
        echo "FAIL unread (no merge base of $base and HEAD$hint)"; exit 1
    fi
    git -C "$top" diff --no-relative --no-renames --name-only -z "$mb" HEAD > "$scratch/paths" ||
        { echo "FAIL unread (cannot list the changed paths since $mb)"; exit 1; }
    while IFS= read -r -d '' p; do
        case "$p" in *$'\n'*) echo "FAIL unread (a changed file name holds a line break)"; exit 1 ;; esac
        paths=$paths$p$'\n'
    done < "$scratch/paths"
    case "${HIMMEL_REPO:-}" in
        /*) root=$HIMMEL_REPO ;;
        *) root=$(himmel_primary_root) || { echo "FAIL unread (cannot find the primary checkout)"; exit 1; } ;;
    esac
    cli=$root/scripts/jira/dist/index.js
    [ -f "$cli" ] || { echo "FAIL unread (no jira CLI at $cli)"; exit 1; }
    jira_run() { node "$cli" "$@" 2>&1; }
    core_lib=$_CORE_SPEC_LIB
    rc=0
    out=$(core_spec_lines "$keys" "${paths%$'\n'}") || rc=$?
    [ -z "$out" ] || printf '%s\n' "$out"
    [ "$rc" -eq 0 ] || { echo "FAIL unread (the core gate helper exited $rc)"; exit 1; }
    [ -n "$out" ] && ! grep -q -v '^PASS ' <<< "$out"
)

core_spec_remedy() {
    local line
    while IFS= read -r line; do
        case "$line" in "FAIL "*) _core_spec_fix "${line#FAIL }" ;; esac
    done <<< "$1" | awk '!seen[$0]++'
}

_core_spec_fix() {
    local line=$1 key id dir rest branch root extra="" slice=""
    key=$(printf '%s\n' "$line" | grep -oE '[A-Za-z][A-Za-z0-9]*-[0-9]+' | head -n 1)
    # shellcheck source=/dev/null
    dir=$(. "$_CORE_SPEC_LIB/jira-project.sh" && jira_mirror_dir) || dir="<mirror dir>"
    local files="--keys $key --spec <spec> --plan <plan> --verdict <spec return> --verdict <plan return>"
    local signercheck="jira release signer-check --mirror $dir --spec <spec> $key   (says who must sign)"
    local words="--signer operator --words \"<words that name every key>\""
    case "$line" in
        *"BYPASS-NEEDS-SPEC"*"needs the operator's own signature"*|*"SPEC-NEEDS-OPERATOR"*)
            case "$line" in
                *"SPEC-NEEDS-OPERATOR"*) rest=${line%)}; rest=${rest% *}; id=${rest##* } ;;
                *) id=${line#*"the chief's signature "}; id=${id%% *} ;;
            esac
            echo "The operator signs it, with every key that $id covers:"
            echo "  $signercheck"
            echo "  jira release operator spec <release> $files --decision <n> $words --supersedes $id" ;;
        *"SPEC-SIGNER-UNKNOWN"*|*"signer records unreadable"*)
            echo "The signer records must read again before anyone signs:"
            echo "  jira release signer-check --mirror $dir $key" ;;
        *"BYPASS-NEEDS-SPEC"*)
            echo "A review is enough, no signature is needed. The return needs a 'Key: $key' line and a 'Reviewed: spec <sha256>' line, and the spec header a 'Key: $key' line."
            echo "  jira release sign-check --route spec-review --keys $key --spec <spec> --plan <plan> --verdict <spec return>"
            echo "  chief: jira release operator spec-review <release> --keys $key --spec <spec> --plan <plan> --verdict <spec return>" ;;
        *"(NO-SPEC)"*|*"(SPEC-STALE)"*)
            case "$line" in
                *"(SPEC-STALE)"*)
                    echo "  jira release spec-check --mirror $dir $key   (names the stale record; a bare SPEC-STALE line means a file could not be read: repair it first)"
                    echo "Then, for every key that record covers:"
                    extra=" --supersedes <that O-id>" ;;
                *) slice=1; echo "Write and review a spec and plan with /minerva, then:" ;;
            esac
            echo "  jira release sign-check $files"
            echo "  $signercheck"
            echo "  chief: jira release operator spec <release> $files --decision <n> --verbatim-file <file>$extra"
            echo "  operator: jira release operator spec <release> $files --decision <n> $words$extra"
            if [ -n "$slice" ]; then
                echo "If $key is a slice of a ticket with a signed spec that covers it, sign that spec again with $key added:"
                echo "  jira release operator spec <release> --keys <every key of the parent's record>,$key --spec <parent spec> --plan <parent plan> --verdict <spec return> --verdict <plan return> --decision <n> --verbatim-file <file> --supersedes <the parent's O-id>"
            fi ;;
        *"is not in the Jira mirror"*)
            echo "Use this instead of the line's hint (a plain 'jira mirror' ignores HIMMEL_JIRA_MIRROR), then run the gate again:"
            echo "  jira mirror --root $dir" ;;
        *"no ticket key"*)
            echo "Put the ticket key in the title as [KEY]." ;;
        *"no jira CLI at "*)
            root=${line#*"no jira CLI at "}; root=${root%/scripts/jira/*}
            echo "Build it in the primary checkout:"
            echo "  (cd $root/scripts/jira && npm ci && npm run build)" ;;
        *"origin's default branch is "*)
            branch=${line#*"origin's default branch is "}; branch=${branch%%,*}
            echo "  git fetch --refmap= origin +refs/heads/$branch:refs/remotes/origin/$branch"
            echo "  git remote set-head origin -a" ;;
        *) echo "Fix what the line names, then run the gate again." ;;
    esac
}
