#!/usr/bin/env bash
# boat-model.sh — the model check: a host proxy, a reverse SSH tunnel and one guest request (sourced by boat-run.sh).

MODEL_PROXY=""
MODEL_SSH=""
BOAT_GUEST_PORT=18765

model_kill() {
    [ -z "$MODEL_SSH" ] || kill "$MODEL_SSH" 2>/dev/null
    [ -z "$MODEL_PROXY" ] || kill "$MODEL_PROXY" 2>/dev/null
    MODEL_SSH="" MODEL_PROXY=""
}

model_skip() {
    log "model check skipped: $1"
    log_event model "$(jq -cn --arg r "$1" '{result: "skipped", reason: $r}')"
    model_kill
}

model_fail() {
    log "model check failed: $1"
    log_event model "$(jq -cn --arg r "$1" '{result: "failed", reason: $r}')"
    model_kill
    return 5
}

model_dispatch_check() {
    local file="$1" v
    {
        echo '#!/bin/bash'
        if [ "$TEST" = 1 ]; then
            for v in HIMMEL_BOAT_TEST HIMMEL_BOAT_API HIMMEL_BOAT_STATE HIMMEL_BOAT_EVIDENCE HIMMEL_BOAT_INPUTS HIMMEL_BOAT_CLOCK HIMMEL_BOAT_FORGE; do
                [ -z "${!v:-}" ] || printf 'export %s=%q\n' "$v" "${!v}"
            done
        fi
        printf 'exec bash %q gate-check --run %q --action model --hold\n' "$HERE/boat-run.sh" "$RUN_ID"
    } >"$file" && chmod 700 "$file"
}

model_start_proxy() {
    local dir="$1" v rc i
    local env_args=(PATH=/usr/bin:/bin "HOME=$HOME" MAX_CASES=1)
    for v in XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS LUNA_VAULT_PATH LUNA_VAULT HANDOVER_DIR; do
        [ -z "${!v:-}" ] || env_args+=("$v=${!v}")
    done
    if [ "$TEST" = 1 ]; then
        for v in HIMMEL_SLIM_SECRETS_BIN HIMMEL_SLIM_UPSTREAM HIMMEL_VERIFY_DIR; do
            [ -z "${!v:-}" ] || env_args+=("$v=${!v}")
        done
        env_args+=("PATH=$PATH")
    fi
    model_dispatch_check "$dir/dispatch-check" || return 5
    may_command || return
    env -i "${env_args[@]}" bash "$REPO_ROOT/scripts/verify/openrouter-slim-runner.sh" --billed --host-proxy \
        --port-file "$dir/port.json" --dataset "$HERE/model-case.jsonl" --family claude --proxy-log "$dir/receipt.jsonl" \
        --proxy-dispatch-check "$dir/dispatch-check" >/dev/null 2>"$dir/proxy.err" 9>&- &
    MODEL_PROXY=$!
    boat_unlock
    for ((i = 0; i < 600; i++)); do
        [ ! -s "$dir/port.json" ] || return 0
        if ! kill -0 "$MODEL_PROXY" 2>/dev/null; then
            wait "$MODEL_PROXY"; rc=$?
            MODEL_PROXY=""
            log "the host proxy did not start (exit $rc): $(tr -d '\000' <"$dir/proxy.err" | cut -c1-300)"
            return 5
        fi
        sleep 0.05
    done
    log "the host proxy did not start within 30s"
    return 5
}

model_stop_proxy() {
    local i
    kill -TERM "$MODEL_PROXY" 2>/dev/null
    for ((i = 0; i < 200; i++)); do
        kill -0 "$MODEL_PROXY" 2>/dev/null || { wait "$MODEL_PROXY" 2>/dev/null; MODEL_PROXY=""; return 0; }
        sleep 0.05
    done
    return 1
}

model_address() {
    local endpoint
    endpoint="$(jq -r '.sshEndpoint // ""' <<<"$1")"
    if [ -n "$endpoint" ]; then
        SSH_HOST="${endpoint%:*}" SSH_PORT="${endpoint##*:}"
        [ "$SSH_HOST" != "$endpoint" ] || return 1
    else
        SSH_HOST="$(jq -r '.machineIp // ""' <<<"$1")" SSH_PORT=22
    fi
    [[ "$SSH_HOST" =~ ^([A-Za-z0-9][A-Za-z0-9.-]*|[0-9a-fA-F]*:[0-9a-fA-F:]+)$ ]] || return 1
    [[ "$SSH_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$SSH_PORT" -le 65535 ]
}

model_check() {
    local i="$1" id dir="$SCRATCH/model" key pp gp="$BOAT_GUEST_PORT" opts=() effective token nonce out rc seen
    id="$(entry_id "$i")"
    [ "$(sha_of "$HERE/model-case.jsonl")" = "$(cfg .model_case_sha256)" ] || { model_fail model-case-digest; return 5; }
    mkdir -m 700 "$dir" || { model_fail setup; return 5; }
    model_start_proxy "$dir" || { rc=$?; model_fail proxy-setup; return "$rc"; }
    pp="$(jq -r '.port // empty' "$dir/port.json")"
    token="$(jq -r '.token // empty' "$dir/port.json")"
    [[ "$pp" =~ ^[0-9]+$ ]] && [[ "$token" =~ ^[A-Za-z0-9-]+$ ]] || { model_fail proxy-port-file; return 5; }
    # shellcheck disable=SC2034
    NEEDLES="$token"
    [ "$pp" != "$gp" ] || gp=$((gp + 1))

    key="$dir/job"
    ssh-keygen -q -t ed25519 -N '' -C himmel-job -f "$key" || { model_fail keygen; return 5; }
    may_command || { rc=$?; model_fail gate; return "$rc"; }
    api POST "/sandboxes/$id/sshkey" "$(jq -cn --arg k "$(cat "$key.pub")" '{key: $k}')"
    rc=$?
    boat_unlock
    [ "$rc" = 0 ] && [ "$API_STATUS" = 200 ] || { model_fail sshkey; return 5; }
    out="$(jq -r '.hostKey // ""' <<<"$API_BODY" | node "$HERE/scan-stream.mjs" hostkey)" || { model_fail malformed-host-key; return 5; }
    log_event host-key "$(jq -cn --arg f "$out" --arg id "$id" '{id: $id, fingerprint: $f}')"
    printf '%s %s\n' "$id" "$(jq -r .hostKey <<<"$API_BODY" | cut -d' ' -f1,2)" >"$dir/known_hosts"
    model_address "$API_BODY" || { model_fail bad-address; return 5; }

    opts=(-F none -i "$key" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o "HostKeyAlias=$id"
        -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$dir/known_hosts" -o GlobalKnownHostsFile=/dev/null
        -o ExitOnForwardFailure=yes -o ConnectTimeout=10 -p "$SSH_PORT")
    effective="$(env -u SSH_AUTH_SOCK /usr/bin/ssh -G "${opts[@]}" "user@$SSH_HOST" 2>/dev/null)"
    if ! { [ "$(grep -c '^identityfile ' <<<"$effective")" = 1 ] && grep -qxF "identityfile $key" <<<"$effective" &&
        grep -qixF "hostname $SSH_HOST" <<<"$effective" && grep -qxF "port $SSH_PORT" <<<"$effective" &&
        grep -qxF "hostkeyalias $id" <<<"$effective" && grep -qxF "user user" <<<"$effective"; }; then
        model_fail ssh-config
        return 5
    fi
    env -u SSH_AUTH_SOCK /usr/bin/ssh "${opts[@]}" -N -R "127.0.0.1:$gp:127.0.0.1:$pp" "user@$SSH_HOST" \
        </dev/null >/dev/null 9>&- 2> >(! grep -q 'Host key verification failed' || : >"$dir/hostkey-bad") &
    MODEL_SSH=$!

    seen=""
    for _ in 1 2 3; do
        sleep 2
        if ! kill -0 "$MODEL_SSH" 2>/dev/null; then
            sleep 0.5
            [ ! -e "$dir/hostkey-bad" ] || { model_fail host-key-mismatch; return 5; }
            model_skip forward-refused
            return 0
        fi
        out="$(send_command "$id" "$(boat_guest_command listen "$gp")" 60)" || { rc=$?; model_fail listen-check; return "$rc"; }
        seen="$(jq -r .stdout <<<"$out")"
        [ -z "$seen" ] || break
    done
    if [ -z "$seen" ] || grep -qvxF "127.0.0.1:$gp" <<<"$seen"; then model_skip listener-not-loopback; return 0; fi
    nonce="$(od -An -N8 -tx8 /dev/urandom | tr -d ' ')"
    out="$(send_command "$id" "$(boat_guest_command echo)" 60 "$nonce")" || { rc=$?; model_fail echo-check; return "$rc"; }
    [ "$(jq -r .stdout <<<"$out")" = "$nonce" ] || { model_skip stdin-echo-mismatch; return 0; }

    out="$(send_command "$id" "$(boat_guest_command model "$gp")" 300 "$token")" || { rc=$?; model_fail guest-output; return "$rc"; }
    log_event model-guest "$(jq -c --arg id "$id" '{id: $id} + .' <<<"$out")"
    model_stop_proxy || { model_fail proxy-did-not-exit; return 5; }
    model_accept "$dir/receipt.jsonl" "$out" || return
    log_event model '{"result": "served"}'
    model_kill
}

model_accept() {
    local receipt="$1" guest="$2" lines usd reason
    lines="$(node "$HERE/scan-stream.mjs" text <"$receipt")" || { model_fail receipt-withheld; return 5; } # read-sink-ok: the receipt in this run's own scratch directory
    lines="$(jq -cs . <<<"$lines" 2>/dev/null)" || { model_fail receipt-unreadable; return 5; }
    log_event receipt "$(jq -cn --argjson l "$lines" '{lines: $l}')"
    reason="$(jq -r '
        [.[] | select(.usd_source != null)] as $r
        | if ($r | length) != 1 then "request-count"
          elif (.[-1].event != "exit" or .[-1].requests != 1) then "no-exit-line"
          elif $r[0].usd_source == "worst-case" then "cost-unavailable"
          elif ($r[0].status != 200 or $r[0].usd_source != "upstream") then "request-failed"
          elif ($r[0].model != "anthropic/claude-haiku-5.5") then "wrong-model"
          elif (($r[0].usd | type) != "number" or $r[0].usd < 0) then "bad-cost"
          else "ok " + ($r[0].usd | tostring) end' <<<"$lines")"
    [[ "$reason" == ok\ * ]] || { model_fail "${reason:-receipt-unreadable}"; return 5; }
    usd="${reason#ok }"
    [ "$(jq -r .exitCode <<<"$guest")" = 0 ] || { model_fail judgment; return 5; }
    jq -r .stdout <<<"$guest" | jq -e --arg id "$(jq -r .id "$HERE/model-case.jsonl")" --argjson usd "$usd" '
        .cases_total == 1 and .cases_passed == 1 and .cases[0].id == $id and ((.cost_usd * 1000000 | round) == ($usd * 1000000 | round))' \
        >/dev/null 2>&1 || { model_fail artifact-mismatch; return 5; }
}
