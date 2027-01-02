#!/usr/bin/env bash
# provider-instabox.sh — sourced by boat-pool.sh when vm.places names InstaBox.
# Each lease is a new machine. Only a refusal before create returns to Boat.
instabox_cli() {
    local secs=${INSTA_CLI_SECS:-${INSTA_LONG_SECS:-360}} foreground=--foreground
    [ -z "${INSTA_CLI_SECS:-}" ] || foreground=""
    timeout ${foreground:+"$foreground"} -k 2 "$secs" env -i HOME="$HOME" PATH="$PATH" LANG=C INSTABOX_NO_UPDATE_CHECK=1 INSTABOX_NO_TELEMETRY=1 instabox "$@" 2>/dev/null
}

instabox_used_up() { jq -L "$HERE/../../evidence" -er 'include "instabox-usage"; used_up' 2>/dev/null; }

instabox_room() {
    local org="$1" config="$2" usage why
    usage=$(INSTA_CLI_SECS=60 instabox_cli usage --org "$org" --json </dev/null) || usage=""
    if why=$(instabox_used_up <<<"$usage"); then log "instabox refused: $why"; return 1; fi
    why=$(jq -L "$HERE/../../evidence" -sr --argjson c "$config" 'include "instabox-usage";
        if length == 1 then .[0] else null end | money_refused($c.maxCredit)' <<<"$usage" 2>/dev/null) || why="its usage answer cannot be read"
    [ -z "$why" ] || { log "instabox refused: $why"; return 1; }
    jq -se --argjson c "$config" '
            def count: type == "number" and . >= 0 and . == floor;
            length == 1 and (.[0] | .org.id == $c.org
                and (.machines | count) and (.limits.maxMachines | count)
                and .machines < .limits.maxMachines and .machines < $c.atOnce
                and (.cost.starts | .enforced == true
                    and (.extraStarts == "fail" or .extraStarts == "pay") and .nextStartUSD == 0
                    and ([.windows[].window] | sort) == ["day","hour","minute"]
                    and all(.windows[]; (.used | count) and (.included | count) and .used < .included
                        and (.window != "day" or .used < $c.startsPerDay))))' <<<"$usage" >/dev/null ||
        { log "instabox refused: no free machine or included start, or limits unsafe or unreadable"; return 1; }
}

instabox_has_image() {
    INSTA_CLI_SECS=60 instabox_cli snapshot ls --json </dev/null |
        jq -es --arg o "$1" --arg n "$2" 'any(.[] | .[]?; .name == $n and .orgId == $o and .status == "ready")' >/dev/null 2>&1
}

instabox_start() {
    local machine="$1" org="$2" snapshot="$3" config="$4" why
    shift 4
    [ "$#" -gt 0 ] || set -- --snapshot "$snapshot" --delete-after "$((TIMEOUT + 900))s"
    instabox_room "$org" "$config" || return 1
    [ -z "${MODEL_KEY:-}" ] || INSTA_CLI_SECS=60 instabox_cli secrets ls --org "$org" --json </dev/null |
        jq -e --arg n "$MODEL_KEY" '[.items[] | select(.name == $n)] | length == 1 and .[0].delivery == "proxy" and .[0].hosts == ["openrouter.ai"]' >/dev/null 2>&1 ||
        { log "instabox refused: the secret $MODEL_KEY is missing, or is not a proxy secret limited to openrouter.ai"; return 1; }
    now
    printf '%s\n' "$NOW" >"$SCRATCH/began"
    INSTA_CLI_SECS=60 instabox_cli create --name "$machine" --org "$org" "$@" \
        --auto-suspend 0 --no-vault --secrets "${MODEL_KEY:-none}" --fail-fast --no-wait --json </dev/null >"$SCRATCH/created" || {
        if jq -e '.error.code == "rate_limited"' "$SCRATCH/created" >/dev/null 2>&1 &&
            INSTA_CLI_SECS=60 instabox_cli ls --json </dev/null |
            jq -es --arg n "$machine" 'length == 1 and (.[0] | type == "array" and all(.[]; (.name | type) == "string" and .name != $n))' >/dev/null 2>&1; then
            why=$(INSTA_CLI_SECS=60 instabox_cli usage --org "$org" --json </dev/null | instabox_used_up) ||
                why=$(instabox_used_up <"$SCRATCH/created")
            log "instabox refused: $why"
            return 1
        fi
        INSTA_ID="$machine" instabox_stop
        return 2
    }
    jq -ers 'select(length == 1) | .[0].machineId | strings | select(test("^[a-zA-Z0-9][a-zA-Z0-9_-]*$"))' "$SCRATCH/created" >"$SCRATCH/id" || {
        INSTA_ID="$machine" instabox_stop
        return 2
    }
}

instabox_mac_set() {
    rented=$(jq -ce '.vm.rentedMac | select((.snapshot | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]*$"))
        and (.minutesPerDay | type == "number" and . >= 1 and . == floor))' "$HOME/.himmel/config.json") ||
        { log "instabox refused: no Mac is rented without snapshot and minutesPerDay in vm.rentedMac of your settings"; return 1; }
    [[ "$(instabox_cli create --help </dev/null)" == *--per-minute* ]] ||
        { log "instabox refused: the installed instabox program cannot rent a Mac by the minute; run: instabox update"; return 1; }
}

instabox_start_mac() {
    local machine="$1" org="$2" snapshot="$3" config="$4" most=$(((TIMEOUT + 239) / 60)) starts="$POOL_ROOT/mac-starts.jsonl" used limit rc
    limit=$(jq .minutesPerDay <<<"$rented") || return 1
    now
    if ! touch "$starts" "$POOL_ROOT/uses.jsonl" || ! used=$(jq -n --argjson now "$NOW" --slurpfile starts "$starts" --slurpfile uses "$POOL_ROOT/uses.jsonl" '
            ($uses | map({key: .machine, value: .minutes}) | from_entries) as $ended
            | [$starts[] | select(.at > $now - 86400) | $ended[.machine] // .most] | add // 0 | ceil'); then
        log "instabox refused: the Mac minutes of the last 24 hours cannot be read"
        return 1
    fi
    [ $((used + most)) -le "$limit" ] ||
        { log "instabox refused: $used of $limit Mac minutes are used in the last 24 hours, and this run may take $most"; return 1; }
    instabox_start "$machine" "$org" "" "$config" --snapshot "$snapshot" --per-minute --max-run-minutes "$most" --delete-after "$((most + 5))m"
    rc=$?
    if [ "$rc" = 2 ] && jq -e '.error.code == "no_capacity"' "$SCRATCH/created" >/dev/null 2>&1; then
        log "instabox refused: no Mac is free there now"
        rc=1
    fi
    [ "$rc" = 1 ] || jq -cn --arg machine "$machine" --argjson at "$NOW" --argjson most "$most" '{$machine, $at, $most}' >>"$starts"
    return "$rc"
}

instabox_runs() {
    local answer last
    now
    last=$((NOW + (MAC ? 300 : 30)))
    until answer=$(INSTA_CLI_SECS=300 instabox_cli wait "$INSTA_ID" --json </dev/null); do
        now
        [ "$NOW" -lt "$last" ] || return 1
        pause 1
    done
    jq -es --arg name "$1" --arg id "$INSTA_ID" 'length == 1 and (.[0] | .id == $id and .name == $name and .state == "running")' <<<"$answer" >/dev/null 2>&1
}

instabox_stop() {
    local answer last
    now
    last=$((NOW + 120))
    until answer=$(INSTA_CLI_SECS=60 instabox_cli rm "$INSTA_ID" --yes --json </dev/null); do
        now
        if [ "$NOW" -ge "$last" ] || ! jq -e '.error.code == "operation_conflict"' <<<"$answer" >/dev/null 2>&1; then
            log "cannot delete $INSTA_ID; server expiry still applies"
            return 1
        fi
        pause 2
    done
}

instabox_pack() (
    objects=$(git -C "$WT" rev-parse --path-format=absolute --git-path objects) && mkdir -p "$SCRATCH/sent" && cd "$WT" || exit 1
    export GIT_OBJECT_DIRECTORY="$SCRATCH/sent" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" GIT_AUTHOR_NAME=pool GIT_AUTHOR_EMAIL=pool@localhost GIT_COMMITTER_NAME=pool GIT_COMMITTER_EMAIL=pool@localhost
    commit=$(git commit-tree "$head^{tree}" -p "$SEND_TREE" -m sync </dev/null) &&
        printf '%s\n^%s\n' "$commit" "$SEND_TREE" | git -c pack.useBitmaps=false pack-objects --revs --thin --stdout -q >"$SCRATCH/sent.pack" && printf '%s\n' "$commit" >"$SCRATCH/sent.commit"
)

instabox_copy() {
    local dest="$1" url="$2" head="$3" under="$4" tree commit said
    if [ -n "$under" ]; then
        tree=$(git -C "$WT" rev-parse "$head^{tree}") && read -r commit <"$SCRATCH/sent.commit" || return 1
        said=$(instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -c \
            "mkdir '$dest' && cd '$dest' && git init -q &&
                git remote add origin '$url' && git remote set-url --push origin no-push &&
                { GIT_TERMINAL_PROMPT=0 timeout 240 git fetch -q --depth=1 '$url' $under </dev/null || { cat >/dev/null; echo no-github; exit 1; }; } &&
                git index-pack --stdin --fix-thin >/dev/null && git checkout -q --detach $commit &&
                git rev-parse 'HEAD^{tree}' | grep -qx $tree" <"$SCRATCH/sent.pack") && return
        [ "$said" != no-github ] || log "the machine could not get the public commit $under from GitHub, so the job did not start; this is no test result"
        return 1
    elif [ -n "$WT" ]; then
        instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -s -- "$dest" "$url" "$head" >/dev/null <<'CHECKOUT'
mkdir "$1" && cd "$1" && git init -q &&
    git remote add origin "$2" && git remote set-url --push origin no-push &&
    GIT_TERMINAL_PROMPT=0 git fetch -q --depth=1 "$2" "$3" && git checkout -q --detach "$3" &&
    [ "$(git rev-parse HEAD)" = "$3" ]
CHECKOUT
    else
        tar -C "$SCRATCH/payload" -cf - . | instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -c \
            "mkdir '$dest' && tar -C '$dest' -xf -" >/dev/null
    fi
}

instabox_run() {
    local dest="$1" job answer rc cut truncated=false
    shift
    job=$(instabox_cli exec "$INSTA_ID" --background --json --cwd "$dest" -- sh -c \
        'mkdir -p ../scratch && TMPDIR="$(cd ../scratch && pwd)" && export TMPDIR && exec "$@" >../stdout 2>../stderr || exit 125' sh "$@" </dev/null | jq -er '.jobId | strings | select(test("^[A-Za-z0-9_-]+$"))') || return 125
    answer=$(INSTA_LONG_SECS=$((TIMEOUT + 60)) instabox_cli jobs wait "$INSTA_ID" "$job" --timeout "${TIMEOUT}s" --json </dev/null)
    rc=$?
    [ "$rc" != 124 ] || jq -e --arg job "$job" '.jobId == $job and .exitCode == 124' <<<"$answer" >/dev/null || return 124
    jq -e --arg job "$job" --argjson rc "$rc" '.jobId == $job and .exitCode == $rc' <<<"$answer" >/dev/null || return 125
    cut=$(instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -s -- "$dest" <<'CUT'
cd "$1/.." && for f in stdout stderr; do
    [ "$(wc -c <"$f")" -le 16777216 ] || { tail -c 16777216 "$f" >"$f.cut" && mv "$f.cut" "$f" && echo "cut:$f"; } || exit 1
done
CUT
    ) || return 125
    [[ "$cut" != *cut:* ]] || { truncated=true; : >"$SCRATCH/cut"; log "output cut to the last 16 MiB"; }
    instabox_cli pull "$INSTA_ID" "$dest/../stdout" "$SCRATCH/stdout" </dev/null >/dev/null &&
        instabox_cli pull "$INSTA_ID" "$dest/../stderr" "$SCRATCH/stderr" </dev/null >/dev/null || return 125
    if [ -n "$PAYLOAD" ]; then
        jq -cn --argjson exitCode "$rc" --argjson truncated "$truncated" --rawfile stdout "$SCRATCH/stdout" --rawfile stderr "$SCRATCH/stderr" \
            '{stdout:$stdout,stderr:$stderr,exitCode:$exitCode,stdoutTruncated:$truncated}' || return 125
    else
        cat "$SCRATCH/stdout" && cat "$SCRATCH/stderr" >&2 || return 125
    fi
    return "$rc"
}
