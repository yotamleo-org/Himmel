#!/usr/bin/env bash
# provider-instabox.sh — sourced by boat-pool.sh when vm.places names InstaBox.
# Each lease is a new machine. Only a refusal before create returns to Boat.
instabox_cli() {
    local secs=${INSTA_CLI_SECS:-${INSTA_LONG_SECS:-360}} foreground=--foreground
    [ -z "${INSTA_CLI_SECS:-}" ] || foreground=""
    timeout ${foreground:+"$foreground"} -k 2 "$secs" env -i HOME="$HOME" PATH="$PATH" LANG=C INSTABOX_NO_UPDATE_CHECK=1 INSTABOX_NO_TELEMETRY=1 instabox "$@" 2>/dev/null
}

instabox_used_up() { jq -er -f "$HERE/../../evidence/instabox-starts.jq" 2>/dev/null; }

instabox_room() {
    local org="$1" config="$2" usage money why
    money='def money: type == "number" and . >= 0;
        def rated: if has("extraStartsUSD") then .extraStartsUSD elif .starts.extraMonthUSD == 0 then 0 else null end;
        def unrated: [.starts.extraMonthUSD - rated, 0] | max;
        def spent: .costUSD + unrated;
        def balance: .creditsUSD - ([spent - ([.allowanceUSD, .costUSD] | max), 0] | max);'
    usage=$(INSTA_CLI_SECS=60 instabox_cli usage --org "$org" --json </dev/null) || usage=""
    if why=$(instabox_used_up <<<"$usage"); then log "instabox refused: $why"; return 1; fi
    jq -se "$money"'
        length == 1 and (.[0].cost | (.allowanceUSD | money) and (.creditsUSD | money) and (.costUSD | money)
            and (.overageUSD | money) and (.starts.extraMonthUSD | money) and (rated | money)
            and (if .starts.extraStarts == "pay" then balance > 2 or (.starts.nextStartUSD == 0
                and .overageUSD == 0 and ((([.allowanceUSD - spent, 0] | max) + balance) * 1000000 | round) > 2000000)
              else .overageUSD == 0 and ([.allowanceUSD - spent, 0] | max) + balance > 2 end))' <<<"$usage" >/dev/null 2>&1 ||
        { log "instabox refused: no prepaid money left, or it cannot be read"; return 1; }
    jq -se --argjson c "$config" "$money"'
        .[0].cost
        | if ($c | has("maxCredit")) then (.creditsUsedUSD | type == "number" and . >= 0)
              and (.starts.nextStartUSD | type == "number" and . >= 0)
              and ([.creditsUsedUSD + unrated, spent - .allowanceUSD] | max) + .starts.nextStartUSD + 2 < $c.maxCredit
          else .autoTopUp == false end' <<<"$usage" >/dev/null 2>&1 || {
        if jq -e 'has("maxCredit")' <<<"$config" >/dev/null; then log "instabox refused: the credit used reaches maxCredit, or cannot be read"
        else log "instabox refused: automatic top-up does not read as off; set maxCredit on the instabox entry in vm.places"; fi
        return 1
    }
    jq -se --argjson c "$config" "$money"'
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
    local machine="$1" org="$2" snapshot="$3" why
    instabox_room "$org" "$4" || return 1
    INSTA_CLI_SECS=420 instabox_cli create --name "$machine" --org "$org" --snapshot "$snapshot" --delete-after "$((TIMEOUT + 900))s" \
        --auto-suspend 0 --no-vault --secrets none --fail-fast --ready-timeout 5m --json </dev/null >"$SCRATCH/created" || {
        # The same code can follow an accepted start, and rm says "not found" too early: only a list without the name makes it a plain no.
        if jq -e '.error.code == "rate_limited"' "$SCRATCH/created" >/dev/null 2>&1; then
            INSTA_CLI_SECS=60 instabox_cli rm "$machine" --yes </dev/null >/dev/null
            if INSTA_CLI_SECS=60 instabox_cli ls --json </dev/null |
                jq -es --arg n "$machine" 'length == 1 and (.[0] | type == "array" and all(.[]; (.name | type) == "string" and .name != $n))' >/dev/null 2>&1; then
                why=$(INSTA_CLI_SECS=60 instabox_cli usage --org "$org" --json </dev/null | instabox_used_up) || why="it takes no new start right now"
                log "instabox refused: $why"
                return 1
            fi
        fi
        INSTA_ID="$machine" instabox_stop
        return 2
    }
    jq -ers --arg name "$machine" 'select(length == 1) | .[0] | select(.name == $name and .state == "running")
        | .id | strings | select(test("^[a-zA-Z0-9][a-zA-Z0-9_-]*$"))' "$SCRATCH/created" >"$SCRATCH/id" || {
        local left
        left=$(jq -r --arg name "$machine" 'select(.name == $name) | .id | strings | select(test("^[a-zA-Z0-9][a-zA-Z0-9_-]*$"))' "$SCRATCH/created" 2>/dev/null)
        INSTA_ID="${left:-$machine}" instabox_stop
        return 2
    }
}

instabox_stop() {
    INSTA_CLI_SECS=60 instabox_cli rm "$INSTA_ID" --yes </dev/null >/dev/null || log "cannot delete $INSTA_ID; server expiry still applies"
}

instabox_copy() {
    local dest="$1" url="$2" head="$3"
    if [ -n "$SEND_TREE" ]; then
        tar -C "$SCRATCH/send" -cf - . | instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -c \
            "mkdir '$dest' && tar -C '$dest' -xf - && cd '$dest' && git init -q && git add -A -f &&
                git -c user.name=pool -c user.email=pool@localhost commit -q --allow-empty -m sync" >/dev/null
    elif [ -n "$WT" ]; then
        instabox_cli exec "$INSTA_ID" --stdin --timeout 300 -- sh -s -- "$dest" "$url" "$head" >/dev/null <<'CHECKOUT'
mkdir "$1" && cd "$1" && git init -q &&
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
        'exec "$@" >../stdout 2>../stderr' sh "$@" </dev/null | jq -er '.jobId | strings | select(test("^[A-Za-z0-9_-]+$"))') || return 125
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
    [[ "$cut" != *cut:* ]] || { truncated=true; log "output cut to the last 16 MiB"; }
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
