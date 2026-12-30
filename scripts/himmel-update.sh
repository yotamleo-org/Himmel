#!/usr/bin/env bash
# Update an existing himmel checkout; the shared engine behind `himmelctl update`.
# Full model: docs/setup/updating.md.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
# shellcheck source=guardrails/lib.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/guardrails/lib.sh"
# shellcheck source=lib/cadence-format.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/cadence-format.sh"
# shellcheck source=lib/resolve-hermes-py.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/resolve-hermes-py.sh"
# shellcheck source=lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/load-dotenv.sh"
# shellcheck source=lib/resolve-bun.sh
. "$ROOT/scripts/lib/resolve-bun.sh"
# shellcheck source=scripts/lib/claude-version.sh
. "$ROOT/scripts/lib/claude-version.sh"
# shellcheck source=scripts/lib/update-channel.sh
. "$ROOT/scripts/lib/update-channel.sh"
prefer_bun_on_path

UPD_VERBOSE=0
UPD_NO_COLOR=0
UPD_NO_SUDO=0
UPD_TTY_OUT=0
UPD_COLOR=0
UPD_LOG=""
case "${HIMMEL_UPDATE_VERBOSE:-}" in 1|true) UPD_VERBOSE=1 ;; esac
case "${HIMMEL_UPDATE_NO_SUDO:-}" in 1|true) UPD_NO_SUDO=1 ;; esac

upd_interactive() {
    case "${HIMMEL_UPDATE_INTERACTIVE:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    [ -t 0 ] && [ "$UPD_TTY_OUT" = 1 ]
}

is_dirty_tracked() {
    local dir="${1:-.}"
    local out
    out=$(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null) || {
        echo "is_dirty_tracked: git status failed in $dir - treating as dirty" >&2
        return 0
    }
    [ -n "$out" ]
}

report_plugin_gap() {
    local market_json="${HIMMEL_MARKETPLACE_JSON:-$ROOT/marketplace/.claude-plugin/marketplace.json}"
    local installed_json="${HIMMEL_INSTALLED_PLUGINS_JSON:-$HOME/.claude/plugins/installed_plugins.json}"

    echo ""
    echo "==> himmel-marketplace plugin install-state"

    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH (cannot compute plugin gap)."
        _ver_row plugins - - unknown "jq not on PATH"
        return 0
    fi
    if [ ! -f "$market_json" ]; then
        echo "    skip: marketplace manifest not found ($market_json)."
        _ver_row plugins - - n/a "marketplace manifest not found"
        return 0
    fi
    if [ ! -f "$installed_json" ]; then
        echo "    skip: installed-plugins state not found ($installed_json)."
        _ver_row plugins - - n/a "no installed-plugins state (no Claude plugins installed)"
        return 0
    fi

    local mp_name declared installed_specs
    mp_name=$(jq -r '.name // "himmel"' "$market_json" 2>/dev/null | tr -d '\r' || true)
    [ -z "$mp_name" ] && mp_name="himmel"
    declared=$(jq -r '.plugins[].name' "$market_json" 2>/dev/null | tr -d '\r' || true)
    installed_specs=$(jq -r '.plugins | keys[]' "$installed_json" 2>/dev/null | tr -d '\r' || true)

    if [ -z "$declared" ]; then
        echo "    skip: no plugins declared in $market_json."
        _ver_row plugins - - n/a "no plugins declared"
        return 0
    fi

    local total=0 ok=0 missing="" shadowed="" drifted="" unknown_ver="" name other iv sv
    local mp_dir="" rel fv behind="" behind_n=0 unknown_n=0 behind_text="" counts detail no_pin="" uncompared
    mp_dir=$(jq -r --arg m "$mp_name" '.[$m].source | select(.source == "directory") | .path // empty' \
        "$(dirname "$installed_json")/known_marketplaces.json" 2>/dev/null | tr -d '\r' || true)
    # shellcheck disable=SC2016  # $k is a jq --arg, not a shell variable
    local entry_q='(.plugins[$k] // []) | (map(select(.scope == "user"))[0] // .[0])'
    while IFS= read -r name; do
        [ -z "$name" ] && continue
        total=$((total + 1))
        other=$(printf '%s\n' "$installed_specs" | grep "^$name@" | grep -v -Fx "$name@$mp_name" | head -1 || true)
        if [ -n "$other" ]; then
            shadowed="$shadowed  $name  (currently: $other)
"
        elif printf '%s\n' "$installed_specs" | grep -Fxq "$name@$mp_name"; then
            ok=$((ok + 1))
            iv=$(jq -r --arg k "$name@$mp_name" "$entry_q | .version // empty" "$installed_json" 2>/dev/null | tr -d '\r' || true)
            lp="$ROOT/marketplace/plugins/$name/.claude-plugin/plugin.json"
            sv=$(jq -r '.version // empty' "$lp" 2>/dev/null | tr -d '\r' || true)
            bad_src=0
            if [ -f "$lp" ] && ! jq -e . "$lp" >/dev/null 2>&1; then
                bad_src=1
            fi
            if [ -z "$sv" ] && [ "$bad_src" = 0 ]; then
                sv=$(jq -r --arg n "$name" '[.plugins[] | select(.name == $n) | .version // empty][0] // empty' "$market_json" 2>/dev/null | tr -d '\r' || true)
            fi
            rel=""
            [ -z "$mp_dir" ] || rel=$(jq -r --arg n "$name" '[.plugins[] | select(.name == $n) | .source | if type == "object" then .source else . end | strings][0] // empty' \
                "$mp_dir/.claude-plugin/marketplace.json" 2>/dev/null | tr -d '\r' || true)
            case "$rel" in
                "") [ -z "$mp_dir" ] || bad_src=1 ;;
                ./*)
                    fv=$(jq -r '.version | strings' "$mp_dir/$rel/.claude-plugin/plugin.json" 2>/dev/null | tr -d '\r' || true)
                    [ -n "$fv" ] || fv=$(jq -r --arg n "$name" '[.plugins[] | select(.name == $n) | .version | strings][0] // empty' \
                        "$mp_dir/.claude-plugin/marketplace.json" 2>/dev/null | tr -d '\r' || true)
                    [ -n "$fv" ] || bad_src=1
                    iv="$fv" ;;
            esac
            if [ "$bad_src" = 1 ]; then
                unknown_ver="$unknown_ver $name"
            elif [ -z "$sv" ]; then
                if [ -z "$iv" ]; then
                    iv=$(jq -r --arg k "$name@$mp_name" "$entry_q | .gitCommitSha // empty" "$installed_json" 2>/dev/null | tr -d '\r' | cut -c1-7 || true)
                fi
                if [ -z "$iv" ]; then
                    unknown_ver="$unknown_ver $name"
                else
                    no_pin="$no_pin $name"
                fi
            elif [ -z "$iv" ]; then
                unknown_ver="$unknown_ver $name"
            elif [ "$iv" != "$sv" ]; then
                drifted="$drifted $name($iv->$sv)"
                if [ "$(_node_vs_pin "$iv" "$sv")" != ahead ]; then
                    behind="$behind $name($iv->$sv)"
                    behind_n=$((behind_n + 1))
                fi
            fi
        else
            missing="$missing  claude plugin install $name@$mp_name
"
        fi
    done <<EOF
$declared
EOF

    [ "$behind_n" -eq 0 ] || behind_text="$behind_n behind the checkout:$behind"
    uncompared="$unknown_ver$no_pin"
    if [ -n "$uncompared" ]; then
        unknown_n=$(printf '%s\n' "$uncompared" | wc -w | tr -d ' ')
        behind_text="${behind_text:+$behind_text; }$unknown_n not compared (no version to read):$uncompared"
    fi
    counts="$ok/$total @$mp_name plugins installed, ${behind_text:-none older than the checkout}."
    detail="$ok/$total @$mp_name installed, ${behind_text:-none older than the checkout}"

    if [ -z "$missing" ] && [ -z "$shadowed" ]; then
        echo "    $counts"
        if [ "$behind_n" -gt 0 ]; then
            _probe_tool_row plugins behind "$detail"
        elif [ -n "$uncompared" ]; then
            _probe_tool_row plugins not-compared "$detail"
        else
            _probe_tool_row plugins up-to-date "$detail"
        fi
        if [ -n "$unknown_ver" ]; then
            _ver_row plugins "$ok/$total installed" "$total declared" unknown "could not read version for:$unknown_ver${drifted:+; version drift:$drifted}"
        elif [ -n "$drifted" ]; then
            _ver_row plugins "$ok/$total installed" "$total declared" behind "version drift:$drifted"
        else
            _ver_row plugins "$ok/$total installed" "$total declared" current
        fi
        return 0
    fi

    _ver_row plugins "$ok/$total installed" "$total declared" behind "some not installed from @$mp_name, or shadowed by another marketplace${drifted:+; version drift:$drifted}"
    echo "    $ok/$total @$mp_name plugins installed from @$mp_name."
    [ -z "$behind_text" ] || echo "    of those installed: $behind_text."
    if [ -n "$missing" ]; then
        _probe_tool_row plugins skipped "$(printf '%s' "$missing" | sed 's/^ *//' | paste -sd ';' - | sed 's/;/; /g')"
    elif [ -n "$shadowed" ]; then
        _probe_tool_row plugins skipped "shadowed by another marketplace — see the migrate command above"
    fi
    if [ -n "$missing" ]; then
        echo ""
        echo "    Not installed — install from @$mp_name:"
        printf '%s' "$missing"
    fi
    if [ -n "$shadowed" ]; then
        echo ""
        echo "    Served from another marketplace (its autoUpdate can shadow the @$mp_name pin):"
        printf '%s' "$shadowed"
        echo "    → migrate each to the pinned @$mp_name source (operator-present):"
        echo "        bash scripts/machine-setup/migrate-plugin-to-himmel.sh --apply <name@market> ..."
    fi
    return 0
}

update_hermes() {
    local mode="$1"
    local root="${HERMES_HOME:-}"
    if [ -z "$root" ]; then
        if [ -n "${LOCALAPPDATA:-}" ]; then root="$LOCALAPPDATA/hermes"
        else root="$HOME/.hermes"
        fi
    fi
    local src="$root/hermes-agent"
    [ -d "$src/.git" ] || { [ -d "$root/.git" ] && src="$root"; }

    echo ""
    echo "==> hermes update"
    if [ ! -d "$src/.git" ]; then
        echo "    skip: hermes not installed as a git checkout ($src) — see docs/hermes-runbook.md."
        return 0
    fi
    if ! git -C "$src" remote get-url origin 2>/dev/null | grep -q "NousResearch/hermes-agent"; then
        echo "    skip: $src is not a NousResearch/hermes-agent checkout — leaving it alone."
        return 0
    fi

    local branch remote merge_ref
    branch=$(git -C "$src" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "")
    remote=""; merge_ref=""
    if [ -n "$branch" ]; then
        remote=$(git -C "$src" config "branch.$branch.remote" 2>/dev/null || echo "")
        merge_ref=$(git -C "$src" config "branch.$branch.merge" 2>/dev/null || echo "")
    fi
    if [ -z "$remote" ] || [ -z "$merge_ref" ]; then
        remote="origin"
        merge_ref="HEAD"
    fi

    if [ "$mode" = "check" ]; then
        local here there
        here=$(git -C "$src" rev-parse HEAD 2>/dev/null || echo "?")
        there=$(git -C "$src" ls-remote "$remote" "$merge_ref" 2>/dev/null | cut -f1)
        if [ -z "$there" ]; then
            echo "    skip: could not reach origin (offline?)."
            _ver_row hermes "${here:0:7}" - unknown "could not reach origin"
            return 0
        fi
        if [ "$here" != "$there" ]; then
            echo "    update available — run /himmel-ops:himmel-update (no --check) to pull + reinstall."
            _ver_row hermes "${here:0:7}" "${there:0:7}" behind
        else
            echo "    hermes is current."
            _ver_row hermes "${here:0:7}" "${there:0:7}" current
        fi
        return 0
    fi

    local head_before
    head_before=$(git -C "$src" rev-parse HEAD 2>/dev/null || echo "?")
    local fetch_err fetch_rc
    fetch_err=$(LC_ALL=C git -C "$src" fetch -q "$remote" "$merge_ref" 2>&1 >/dev/null) && fetch_rc=0 || fetch_rc=$?
    if [ "$fetch_rc" -ne 0 ]; then
        if grep -qiE 'could not resolve host|failed to connect|connection timed out|connection refused|operation timed out|network is unreachable|temporary failure in name resolution|could not resolve proxy|no route to host|couldn'"'"'t resolve host|network unreachable' <<< "$fetch_err"; then
            echo "    skip: could not reach origin (offline?)."
            return 0
        fi
        echo "    FAILED: hermes git fetch failed ($(printf '%s' "$fetch_err" | head -n1)) — resolve in $src." >&2
        return 1
    fi
    if ! git -C "$src" merge --ff-only -q FETCH_HEAD 2>/dev/null; then
        local dirty email hist ours old_head dropped
        dirty=$(git -C "$src" status --porcelain 2>/dev/null) || {
            echo "    FAILED: hermes git pull was not fast-forward and the checkout state could not be read — resolve in $src." >&2
            return 1
        }
        email=$(git -C "$src" config user.email 2>/dev/null || true)
        ours=yes
        if [ -z "$dirty" ] && [ -n "$email" ]; then
            hist=$(git -C "$src" log --format='%ae%n%ce' FETCH_HEAD..HEAD 2>/dev/null) || {
                echo "    FAILED: hermes git pull was not fast-forward and the local history could not be read — resolve in $src." >&2
                return 1
            }
            hist=$(tr '[:upper:]' '[:lower:]' <<< "$hist")
            email=$(tr '[:upper:]' '[:lower:]' <<< "$email")
            ours=no
            case $'\n'"$hist"$'\n' in *$'\n'"$email"$'\n'*) ours=yes ;; esac
        fi
        if [ "$ours" != no ]; then
            echo "    FAILED: hermes git pull was not fast-forward (local edits / diverged?) — resolve in $src." >&2
            return 1
        fi
        old_head=$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo "?")
        dropped=$(git -C "$src" rev-list --count FETCH_HEAD..HEAD 2>/dev/null || echo "?")
        git -C "$src" tag -f himmel-pre-resync >/dev/null 2>&1 || {
            echo "    FAILED: could not record the rescue tag himmel-pre-resync — refusing to resync $src." >&2
            return 1
        }
        git -C "$src" reset --hard -q FETCH_HEAD 2>/dev/null || {
            echo "    FAILED: hermes resync to upstream HEAD failed — resolve in $src." >&2
            return 1
        }
        echo "    upstream rewrote history — resynced $old_head -> $(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo '?') ($dropped orphaned upstream commit(s) re-pointed; previous HEAD kept at tag himmel-pre-resync)."
    fi
    local py
    py="$(resolve_hermes_py "$src")" || py=""
    if hermes_pm_launcher "$src" >/dev/null; then
        echo "    note: hermes is PM-managed (.hermes/bin/hermes) — code pulled; dependencies are refreshed by hermes itself, no pip editable refresh."
    elif [ -n "$py" ] && [ -x "$py" ]; then
        "$py" -m pip --version >/dev/null 2>&1 \
            || "$py" -m ensurepip --upgrade >/dev/null 2>&1 \
            || echo "    warn: could not bootstrap pip in the hermes venv (ensurepip failed) — see docs/hermes-runbook.md." >&2
        echo "    refreshing editable install (deps may have changed)…"
        if ! "$py" -m pip install -e "$src" --quiet; then
            echo "    FAILED: pip editable refresh failed — see docs/hermes-runbook.md (recover a broken venv pip)." >&2
            return 1
        fi
    else
        echo "    note: hermes venv python not found — code pulled, but run 'pip install -e .' in the venv if pyproject changed."
    fi
    local head_after
    head_after=$(git -C "$src" rev-parse HEAD 2>/dev/null || echo "?")
    restart_hermes_gateways "$head_before" "$head_after"
    return 0
}

review_panels_in_flight() {
    local rows pid args word exact i script line proc="${HIMMEL_UPDATE_PROC_ROOT:-/proc}"
    local -a argv
    rows=$(ps -ww -eo pid=,args= 2>/dev/null) || return 1
    while read -r pid args; do
        case "$args" in *critic-panel.sh*|*panel-first-pass.sh*|*critic-first-pass.sh*) ;; *) continue ;; esac
        argv=() exact=0
        if [ -r "$proc/$pid/cmdline" ]; then
            while IFS= read -r -d '' word; do argv+=("$word"); exact=1; done 2>/dev/null < "$proc/$pid/cmdline"
        fi
        [ "$exact" = 1 ] || read -r -a argv <<< "$args"
        case "${argv[0]##*/}" in bash|sh) ;; *) continue ;; esac
        i=1
        while [[ ${argv[i]-} == [-+]* ]]; do
            [[ ${argv[i]} =~ ^-[a-zA-Z]*c ]] && continue 2
            [[ ${argv[i]} =~ ^([-+][a-zA-Z]*[oO]|--rcfile|--init-file)$ ]] && i=$((i + 1))
            i=$((i + 1))
        done
        if [ "$exact" = 0 ]; then
            while [ "$i" -lt "${#argv[@]}" ] && [[ ! ${argv[i]} =~ (^|/)(critic-panel|panel-first-pass|critic-first-pass)\.sh$ ]]; do i=$((i + 1)); done
        fi
        script=${argv[i]-}; script=${script##*/}
        case "$script" in critic-panel.sh|panel-first-pass.sh|critic-first-pass.sh) ;; *) continue ;; esac
        line="pid $pid $script"
        for ((i = i + 1; i < ${#argv[@]}; i++)); do
            case "${argv[i]}" in --branch|--head) line="$line ${argv[i]} ${argv[i + 1]-}" ;; esac
        done
        printf '%s\n' "$line"
    done <<< "$rows"
    return 0
}

wait_for_review_panels() {
    local bound="${HIMMEL_UPDATE_GATEWAY_WAIT_SECS:-300}" waited=0 step panels
    case "$bound" in ''|*[!0-9]*) bound=300 ;; esac
    bound=$((10#$bound))
    while :; do
        if ! panels=$(review_panels_in_flight); then
            GATEWAY_HELD_FOR="could not read the process list, so a running review cannot be ruled out"
            return 1
        fi
        [ -z "$panels" ] && return 0
        panels=${panels//$'\n'/; }
        if [ "$waited" -ge "$bound" ]; then
            GATEWAY_HELD_FOR="waited ${waited}s for the review panel still running: $panels"
            return 1
        fi
        [ "$waited" -eq 0 ] && echo "    waiting up to ${bound}s for a running review panel before the gateway restart: $panels"
        step=$((bound - waited)); [ "$step" -gt 10 ] && step=10
        sleep "$step"
        waited=$((waited + step))
    done
}

restart_hermes_gateways() {
    local old_head="$1" new_head="$2"
    [ "$old_head" = "$new_head" ] && return 0
    if ! command -v systemctl >/dev/null 2>&1; then
        echo "    note: hermes-gateway units may be running pre-pull code — systemctl not found; restart by hand: systemctl --user restart hermes-gateway.service (multiplexer) or hermes-gateway-<profile>.service"
        return 0
    fi
    local units unit errfile
    errfile=$(mktemp 2>/dev/null) || errfile=""
    if ! units=$(systemctl --user list-units 'hermes-gateway.service' 'hermes-gateway-*.service' --state=running --plain --no-legend 2>"${errfile:-/dev/null}"); then
        local errline
        errline=$(head -n1 "${errfile:-/dev/null}" 2>/dev/null)
        [ -n "$errfile" ] && rm -f "$errfile"
        echo "    warn: could not list hermes-gateway units (systemctl --user list-units failed: ${errline:-no error output}) — if a gateway is running it still has pre-pull code; restart by hand: systemctl --user restart hermes-gateway.service (multiplexer) or hermes-gateway-<profile>.service" >&2
        return 0
    fi
    [ -n "$errfile" ] && rm -f "$errfile"
    units=$(printf '%s\n' "$units" | awk '{print $1}')
    [ -z "$units" ] && return 0
    echo "    hermes checkout moved — restarting running hermes-gateway units..."
    local left="${units//$'\n'/ }"
    while IFS= read -r unit; do
        [ -z "$unit" ] && continue
        if ! wait_for_review_panels; then
            echo "    pending: hermes-gateway restart NOT done (these units still run pre-pull code) — $GATEWAY_HELD_FOR — after that review ends, run: systemctl --user restart $left"
            return 0
        fi
        left="${left#"$unit"}"; left="${left# }"
        if systemctl --user restart "$unit" >/dev/null 2>&1; then
            echo "    restarted $unit"
        else
            echo "    warn: failed to restart $unit — run 'systemctl --user restart $unit' by hand." >&2
        fi
    done <<< "$units"
    return 0
}

codex_must_wait() {
    local t3="${T3CODE_HOME:-$HOME/.t3}/userdata" busy names settings='{}'
    CODEX_WAIT=""
    if ! busy="$(bash "$ROOT/scripts/t3/thread-list.sh" --guard "$t3" 2>&1)" || [ -z "$busy" ]; then
        CODEX_WAIT="it cannot be told whether a Codex session is working (${busy:-no answer})"
        return 0
    fi
    [ "$busy" != '{"working":0,"unnamed":0,"instances":{}}' ] || { codex_say_unseen; return 1; }
    [ ! -e "$t3/settings.json" ] || settings="$(cat "$t3/settings.json" 2>/dev/null)"
    if ! names="$(printf '%s' "$busy" | jq -r --argjson s "${settings:-null}" '
            if ($s | type) != "object" or (.working | type) != "number" or (.unnamed | type) != "number" or (.instances | type) != "object"
               or (.working > 0 and .unnamed == 0 and ([.instances[] | select(. > 0)] | length) == 0) then error("unread") else . end
            | ([.instances | to_entries[] | select(.value > 0) | .key
                | . as $id
                | select((($s.providerInstances[$id].driver?) // ($id | capture("^(?<d>claudeAgent|antigravity)(_|$)").d) // "codex")
                    | . != "claudeAgent" and . != "antigravity")]
               + (if .unnamed > 0 then ["a session that names no profile"] else [] end)) | join(", ")' 2>/dev/null)"; then
        CODEX_WAIT="it cannot be told whether a Codex session is working (unreadable answer or T3 settings)"
        return 0
    fi
    [ -n "$names" ] || { codex_say_unseen; return 1; }
    CODEX_WAIT="a session works: $names"
    return 0
}

codex_say_unseen() {
    echo "    WARNING: only Codex sessions inside T3 are looked for. One started outside T3 is not seen: if hooks change, it refuses shell commands until you approve them."
}

codex_waits() {
    echo "    waiting: the Codex setup is left as it is, because $CODEX_WAIT. The next full update tries again. To apply it now all the same: bash scripts/codex/install-himmel-codex.sh"
    STATUS_codex_setup="waiting"; DETAIL_codex_setup="$CODEX_WAIT"
}

clear_retired_harness_entries() {
    local mode="$1"
    local script="$ROOT/scripts/machine-setup/clear-retired-harness-entries.sh"
    [ -f "$script" ] || return 0
    echo ""
    echo "==> retired Codex and Antigravity entries"
    if [ "$mode" = "apply" ]; then
        if codex_must_wait; then
            codex_waits
            return 0
        fi
        bash "$script" --apply || echo "    warn: clearing retired entries failed (non-fatal) — run bash scripts/machine-setup/clear-retired-harness-entries.sh --apply yourself." >&2
    else
        bash "$script" || echo "    warn: listing retired entries failed (non-fatal)." >&2
    fi
    return 0
}

update_codex() {
    local mode="$1"
    echo ""
    echo "==> codex plugin re-sync + hooks.json sanitize"
    local cache="${CODEX_HOME:-$HOME/.codex}/plugins/cache"
    local set_file="$ROOT/scripts/codex/himmel-plugin-set.conf" market="" defaults="" dir name have want v
    if [ -r "$set_file" ]; then
        market=$(tr -d '\r' < "$set_file" | sed -n 's/^marketplace: *//p')
        defaults=" $(tr -d '\r' < "$set_file" | sed -n 's/^default: *//p') "
    fi
    if [ -n "$market" ]; then
        for dir in "$cache/$market"/*/; do
            name="${dir%/}"; name="${name##*/}"
            case "$defaults" in *" $name "*) continue ;; esac
            have=""
            for v in "$dir"*/; do
                v="${v%/}"; v="${v##*/}"
                case "$v" in ''|*[!0-9.]*|.*) continue ;; esac
                have="${have:+$have }$v"
            done
            [ -n "$have" ] || continue
            want=$(jq -r '.version // empty' "$ROOT/marketplace/plugins/$name/.claude-plugin/plugin.json" 2>/dev/null | tr -d '\r') || want=""
            echo "    outside the default set, not refreshed: $name installed $have, checkout ${want:-has no such plugin}"
        done
    fi
    if [ -n "${CODEX_BIN:-}" ]; then
        if [ ! -x "$CODEX_BIN" ]; then
            echo "    skip: CODEX_BIN set but not executable ($CODEX_BIN)."
            [ ! -d "$cache" ] || upd_left "Codex" "CODEX_BIN set but not executable"
            return 0
        fi
    elif ! command -v codex >/dev/null 2>&1; then
        echo "    skip: codex CLI not on PATH — codex side not provisioned."
        [ ! -d "$cache" ] || upd_left "Codex" "codex CLI not on PATH"
        return 0
    fi
    if [ ! -d "$cache" ]; then
        echo "    skip: no codex plugin cache ($cache) — run scripts/codex/install-himmel-codex.sh first."
        return 0
    fi
    local installer="$ROOT/scripts/codex/install-himmel-codex.sh"
    if [ ! -f "$installer" ]; then
        echo "    skip: install-himmel-codex.sh not found ($installer)."
        return 0
    fi
    if [ "$mode" = "check" ]; then
        echo "    codex provisioned — /himmel-ops:himmel-update (no --check) will re-sync plugins."
        return 0
    fi
    if codex_must_wait; then
        codex_waits
        return 0
    fi
    if ! bash "$installer"; then
        echo "    warn: codex re-provision failed. Update Codex if the lines above say it is too old, then run bash scripts/codex/install-himmel-codex.sh once more." >&2
        upd_left "Codex" "re-provision failed"
        chain_rc=1
    fi
    return 0
}

update_antigravity_backstop() {
    local mode="$1"
    local installer="$ROOT/scripts/antigravity/install-antigravity-backstop.sh"
    local setup_lib="$ROOT/scripts/t3/harness-setup.sh"
    [ -f "$installer" ] && [ -f "$setup_lib" ] || return 0
    # shellcheck source=scripts/t3/harness-setup.sh
    # shellcheck disable=SC1091
    . "$setup_lib"
    harness_setup antigravity || return 0
    echo ""
    echo "==> antigravity user-scope hook backstop"
    if [ "$mode" = "check" ]; then
        bash "$installer" --check || true
        return 0
    fi
    if ! bash "$installer"; then
        echo "    warn: antigravity backstop install failed (non-fatal) — run bash scripts/antigravity/install-antigravity-backstop.sh yourself." >&2
    fi
    return 0
}

_cli_realpath() {
    local p="$1" dir link hops=0
    [ -n "$p" ] || return 1
    if [ -d "$p" ]; then (cd "$p" && pwd -P); return; fi
    while :; do
        dir="$(cd "$(dirname "$p")" && pwd -P)" || return 1
        p="$dir/${p##*/}"
        [ -L "$p" ] || { printf '%s\n' "$p"; return 0; }
        [ "$hops" -lt 40 ] || return 1
        hops=$((hops + 1))
        link="$(readlink "$p")" || return 1
        case "$link" in /*) p="$link" ;; *) p="$dir/$link" ;; esac
    done
}

_cli_owner() {
    local p="$1"
    if command -v pacman >/dev/null 2>&1 && pacman -Qo "$p" >/dev/null 2>&1; then
        echo pacman; return 0
    fi
    case "$p" in
        */node_modules/*)                           echo npm ;;
        */Cellar/*|/opt/homebrew/*|*/linuxbrew/*)   echo brew ;;
    esac
    return 0
}

_cli_bare_version() {
    printf '%s\n' "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*' | head -1 || true
}

_npm_latest() {
    command -v npm >/dev/null 2>&1 || return 0
    local out="" cache
    # prim-ok: the himmel-update suites run a copy of this script in a clone holding only the libs each lists (no prim.sh), and a missing lib would silently drop the version probe
    cache="$(mktemp -d "${TMPDIR:-/tmp}/himmel-npm-view.XXXXXX")" || return 0
    if command -v timeout >/dev/null 2>&1; then
        out="$(npm_config_cache="$cache" timeout 30 npm view "$1" version 2>/dev/null)" || out=""
    else
        out="$(npm_config_cache="$cache" npm view "$1" version 2>/dev/null)" || out=""
    fi
    rm -rf "$cache"
    _cli_bare_version "$out"
}

_codex_is_shim() {
    local r
    r="$(_cli_realpath "$1" 2>/dev/null || echo "$1")"
    [ "${r##*/}" = codex-exec-shim.sh ]
}

_codex_real_on_path() {
    local d dirs
    IFS=: read -ra dirs <<< "${PATH:-}"
    for d in ${dirs[@]+"${dirs[@]}"}; do
        case "$d" in /*) ;; *) continue ;; esac
        [ -f "$d/codex" ] && [ -x "$d/codex" ] || continue
        _codex_is_shim "$d/codex" && continue
        printf '%s\n' "$d/codex"; return 0
    done
    return 1
}

_sync_codex_cli() {
    local mode="$1" bin inst latest path owner cmd rc=0 out after gate_rc
    if [ -n "${CODEX_BIN:-}" ] && ! _codex_is_shim "$CODEX_BIN"; then
        bin="$CODEX_BIN"; [ -x "$bin" ] || bin=""
    else
        bin="$(_codex_real_on_path || true)"
    fi
    if [ -z "$bin" ]; then
        echo "    codex: not on PATH — nothing to update."
        _ver_row codex - - n/a "not on PATH"
        return 0
    fi
    inst="$(_cli_bare_version "$("$bin" --version 2>/dev/null || true)")"
    latest="$(_npm_latest @openai/codex)"
    path="$(_cli_realpath "$bin" 2>/dev/null || echo "$bin")"
    owner="$(_cli_owner "$path")"
    case "$owner" in
        npm)    cmd="npm install -g @openai/codex@latest" ;;
        brew)   cmd="brew upgrade codex" ;;
        pacman) cmd="sudo pacman -Syu $(pacman -Qoq "$path" 2>/dev/null || echo codex)" ;;
        *)      cmd="reinstall $path from https://github.com/openai/codex/releases/latest" ;;
    esac
    _semver_cmp "$inst" "$latest" || rc=$?
    case "$rc" in
        1)
            echo "    codex ${inst:-?} is current (latest $latest)."
            _probe_tool_row codex up-to-date "$inst"
            _ver_row codex "$inst" "$latest" current
            return 0 ;;
        0) ;;
        *)
            echo "    codex ${inst:-?} vs latest ${latest:-?} — cannot compare (report only)."
            _probe_tool_row codex skipped "cannot compare ${inst:-?} with ${latest:-?}"
            _ver_row codex "${inst:--}" "${latest:--}" unknown "cannot compare"
            return 0 ;;
    esac
    echo "    codex $inst -> $latest available (installed via ${owner:-unknown}: $path)."
    if [ "$mode" = "check" ]; then
        _probe_tool_row codex skipped "$inst -> $latest update available — run without --check"
        _ver_row codex "$inst" "$latest" behind "run /himmel-ops:himmel-update to upgrade"
        return 0
    fi
    local standalone_update=0 help_text=""
    if [ -z "$owner" ] && [ "$bin" = "$HOME/.local/bin/codex" ] && [ -O "$path" ] && [ -w "$path" ]; then
        help_text="$("$bin" --help 2>/dev/null || true)"
        if grep -qE '^[[:space:]]+update[[:space:]]' <<< "$help_text"; then
            standalone_update=1
            cmd="$bin update"
        fi
    fi
    if { [ "$owner" != "npm" ] || [ ! -O "$path" ] || [ ! -w "$path" ]; } \
        && [ "$standalone_update" -ne 1 ]; then
        echo "    needs you: $cmd (not auto-upgrading $path)."
        _probe_tool_row codex skipped "$inst -> $latest — needs you: $cmd"
        _ver_row codex "$inst" "$latest" behind "needs you: $cmd"
        return 0
    fi
    if [ "$owner" = "npm" ]; then
        local npm_root
        npm_root="$(npm root -g 2>/dev/null)" || npm_root=""
        npm_root="$(_cli_realpath "$npm_root" 2>/dev/null)" || npm_root=""
        case "$npm_root:$path" in
            ?*:"$npm_root"/@openai/codex/*) ;;
            *)
                cmd="use the npm that owns the selected Codex ($path), then npm install -g @openai/codex@latest"
                echo "    needs you: $cmd"
                _probe_tool_row codex skipped "$inst -> $latest — needs you: $cmd"
                _ver_row codex "$inst" "$latest" behind "needs you: $cmd"
                return 0 ;;
        esac
    fi
    gate_rc=0
    _vm_proof_gate codex_cli || gate_rc=$?
    if [ "$gate_rc" -ne 0 ]; then
        echo "    not upgrading: codex stays on $inst (latest $latest)." >&2
        _probe_tool_row codex skipped "HELD by the VM-first gate — $inst -> $latest, then: $cmd"
        _ver_row codex "$inst" "$latest" behind "held by the VM-first gate"
        return 0
    fi
    if [ "$standalone_update" -eq 1 ]; then
        out="$("$bin" update 2>&1)" || rc=$?
    else
        out="$(npm install -g @openai/codex@latest 2>&1)" || rc=$?
    fi
    after="$(_cli_bare_version "$("$bin" --version 2>/dev/null || true)")"
    if [ "$after" = "$latest" ]; then
        echo "    codex $inst -> $after (upgraded via ${owner:-standalone})."
        _probe_tool_row codex updated "$inst -> $after"
        _ver_row codex "$after" "$latest" current
    else
        echo "    codex upgrade failed — $(_last_line_trimmed "$out")" >&2
        echo "    retry by hand: $cmd" >&2
        _probe_tool_row codex failed "$inst stays; retry: $cmd"
        _ver_row codex "$inst" "$latest" behind "upgrade failed"
    fi
    return 0
}

_sync_claude_cli() {
    local mode="$1" bin inst latest path owner cmd rc=0 out after gate_rc floor_rc=0 below=0 behind=0
    bin="${CLAUDE_BIN:-$(command -v claude 2>/dev/null || true)}"
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        echo "    claude: not on PATH."
        _ver_row claude - - n/a "not on PATH"
        return 0
    fi
    inst="$(_cli_bare_version "$("$bin" --version 2>/dev/null || true)")"
    latest="$(_npm_latest @anthropic-ai/claude-code)"
    if [ -n "$inst" ]; then
        claude_version_lt "$inst" "$CLAUDE_MIN_VERSION" || floor_rc=$?
        [ "$floor_rc" -eq 0 ] && below=1
    fi
    _semver_cmp "$inst" "$latest" || rc=$?
    [ "$rc" -eq 0 ] && behind=1
    if [ "$below" -eq 0 ] && [ "$behind" -eq 0 ]; then
        if [ "$rc" -eq 1 ]; then
            echo "    claude $inst is current (latest $latest)."
            _probe_tool_row claude up-to-date "$inst"
            _ver_row claude "$inst" "$latest" current # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        else
            echo "    claude ${inst:-?} vs latest ${latest:-?} — cannot compare (report only)."
            _probe_tool_row claude skipped "cannot compare ${inst:-?} with ${latest:-?}"
            _ver_row claude "${inst:--}" "${latest:--}" unknown "cannot compare" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        fi
        return 0
    fi
    path="$(_cli_realpath "$bin" 2>/dev/null || echo "$bin")"
    owner="$(_cli_owner "$path")"
    case "$owner" in
        npm)    cmd="npm install -g @anthropic-ai/claude-code@latest" ;;
        brew)   cmd="brew upgrade claude-code" ;;
        pacman) cmd="sudo pacman -Syu $(pacman -Qoq "$path" 2>/dev/null || echo claude-code)" ;;
        *)      cmd="claude update" ;;
    esac
    if [ "$below" -eq 1 ]; then
        echo "    claude $inst is BELOW the chief-launch floor $CLAUDE_MIN_VERSION (latest ${latest:-?}; installed via ${owner:-native}: $path)."
    else
        echo "    claude $inst -> $latest available (installed via ${owner:-native}: $path)."
    fi
    if [ "$mode" = "check" ]; then
        _probe_tool_row claude skipped "$inst -> ${latest:-?} update available — run without --check"
        _ver_row claude "$inst" "${latest:--}" behind "run /himmel-ops:himmel-update to upgrade" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        return 0
    fi
    if [ "$owner" = "brew" ] || [ "$owner" = "pacman" ] || [ ! -O "$path" ] || [ ! -w "$path" ]; then
        echo "    needs you: $cmd (not auto-upgrading $path)."
        _probe_tool_row claude skipped "$inst -> ${latest:-?} — needs you: $cmd"
        _ver_row claude "$inst" "${latest:--}" behind "needs you: $cmd" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        [ "$below" -eq 0 ] || echo "    FAIL: claude $inst stays below the floor $CLAUDE_MIN_VERSION — chief launches refuse until: $cmd" >&2
        [ "$below" -eq 0 ]
        return
    fi
    gate_rc=0
    _vm_proof_gate claude_cli || gate_rc=$?
    if [ "$gate_rc" -ne 0 ]; then
        echo "    not upgrading: claude stays on $inst (latest ${latest:-?})." >&2
        _probe_tool_row claude skipped "HELD by the VM-first gate — $inst -> ${latest:-?}, then: $cmd"
        _ver_row claude "$inst" "${latest:--}" behind "held by the VM-first gate" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        [ "$below" -eq 0 ]
        return
    fi
    rc=0
    if [ "$owner" = "npm" ]; then
        out="$(npm install -g @anthropic-ai/claude-code@latest 2>&1)" || rc=$?
    else
        out="$("$bin" update 2>&1)" || rc=$?
    fi
    after="$(_cli_bare_version "$("$bin" --version 2>/dev/null || true)")"
    floor_rc=2
    [ -z "$after" ] || { floor_rc=0; claude_version_lt "$after" "$CLAUDE_MIN_VERSION" || floor_rc=$?; }
    if [ "$floor_rc" -eq 1 ]; then
        if [ "$rc" -ne 0 ]; then
            echo "    claude updater exited $rc (now $after) — $(_last_line_trimmed "$out")" >&2
            echo "    retry by hand: $cmd" >&2
            _probe_tool_row claude failed "updater exit $rc ($inst -> $after); retry: $cmd"
            _ver_row claude "$after" "${latest:--}" behind "updater failed" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
            return 1
        elif [ "$after" != "$inst" ]; then
            local after_cmp=0
            _semver_cmp "$after" "$latest" || after_cmp=$?
            if [ "$after_cmp" -eq 0 ]; then
                echo "    claude $inst -> $after (upgraded via ${owner:-native}; latest is $latest)."
                _probe_tool_row claude updated "$inst -> $after (latest $latest)"
                _ver_row claude "$after" "${latest:--}" behind "latest is $latest" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
            elif [ "$after_cmp" -eq 1 ]; then
                echo "    claude $inst -> $after (upgraded via ${owner:-native})."
                _probe_tool_row claude updated "$inst -> $after"
                _ver_row claude "$after" "${latest:--}" current # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
            else
                echo "    claude $inst -> $after (upgraded via ${owner:-native}; latest ${latest:-?} unknown, cannot confirm current)."
                _probe_tool_row claude updated "$inst -> $after (latest ${latest:-?} unknown)"
                _ver_row claude "$after" "${latest:--}" unknown "cannot compare" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
            fi
        else
            echo "    claude upgrade did not change $after — $(_last_line_trimmed "$out")" >&2
            echo "    retry by hand: $cmd" >&2
            _probe_tool_row claude failed "$inst stays; retry: $cmd"
            _ver_row claude "$inst" "${latest:--}" behind "upgrade failed" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
        fi
        return 0
    fi
    echo "    FAIL: claude is still below the floor $CLAUDE_MIN_VERSION after the update (now ${after:-unreadable}) — $(_last_line_trimmed "$out")" >&2
    echo "    chief launches will refuse until fixed; retry by hand: $cmd" >&2
    _probe_tool_row claude failed "still below floor $CLAUDE_MIN_VERSION (${after:-?}); retry: $cmd"
    _ver_row claude "${after:-$inst}" "${latest:--}" behind "BELOW the chief-launch floor $CLAUDE_MIN_VERSION" # launch-profile-ok: version-table label, not a launch; launch-guard-ok: version-table label, not a launch
    return 1
}

sync_agent_clis() {
    local mode="$1" rc=0
    echo ""
    echo "==> codex / claude CLI"
    _sync_codex_cli "$mode"
    _sync_claude_cli "$mode" || rc=1
    return "$rc"
}


_steering_cull_rearm_args() {
    local runner="$1/steering-cull-cadence.sh" line pdir="" chief="" backend="" acct="" ent day time m h
    [ -f "$runner" ] || return 1
    line=$(grep -F -- ' run --repo ' "$runner" | tail -1) || return 1
    [ -n "$line" ] || return 1
    line="${line#* run }"; line="${line%% >> *}"
    eval "set -- $line" 2>/dev/null || return 1
    while [ $# -gt 0 ]; do
        case "$1" in
            --proposal-dir) pdir="${2:-}"; shift ;;
            --chief) chief="${2:-}"; shift ;;
        esac
        shift
    done
    [ -n "$pdir" ] || return 1
    if grep -q 'STEERING_CULL_BACKEND=claude-api' "$runner"; then
        backend=claude-api
        acct=$(sed -n 's/.*HIMMEL_API_ACCOUNT=\([^ ]*\).*/\1/p' "$runner" | head -1)
        [ -n "$acct" ] || return 1
    elif grep -q 'STEERING_CULL_BACKEND=claude-cli' "$runner"; then
        backend=claude-cli
    fi
    ent=$("${STEERING_CULL_CRONTAB:-crontab}" -l 2>/dev/null | grep -F '# HIMMEL-SteeringCull' | head -1) || return 1
    [ -n "$ent" ] || return 1
    m=$(printf '%s' "$ent" | awk '{print $1}'); h=$(printf '%s' "$ent" | awk '{print $2}'); day=$(printf '%s' "$ent" | awk '{print $5}')
    case "$m$h$day" in ''|*[!0-9]*) return 1 ;; esac
    time=$(printf '%02d:%02d' "$((10#$h))" "$((10#$m))")
    printf '%s\n' --force --proposal-dir "$pdir" --day "$day" --time "$time"
    [ -z "$chief" ] || printf '%s\n' --chief "$chief"
    [ -z "$backend" ] || printf '%s\n' --backend "$backend"
    [ -z "$acct" ] || printf '%s\n' --api-account "$acct"
    return 0
}

_cron_entry_time() {
    local bin="$1" tag="$2" ent m h dom mon dow rest
    ent=$("$bin" -l 2>/dev/null | grep -F -- "# $tag" | head -1) || return 1
    [ -n "$ent" ] || return 1
    read -r m h dom mon dow rest <<<"$ent"
    case "$m$h" in ''|*[!0-9]*) return 1 ;; esac
    [ "$dom$mon" = "**" ] || return 1
    printf '%02d:%02d %s\n' "$((10#$h))" "$((10#$m))" "$dow"
}

_runner_flag_value() {
    local runner="$1" pattern="$2" v
    [ -f "$runner" ] || return 1
    v=$(sed -n "$pattern" "$runner" | head -1)
    case "$v" in ''|*[!A-Za-z0-9._/-]*) return 1 ;; esac
    printf '%s\n' "$v"
}

_pipeline_rearm_args() {
    local dir="$1" bin="${PIPELINE_CRONTAB:-crontab}" d fh hv sy he hdow
    local hm sm lm vault feed prom act ig xm
    fh=$(_cron_entry_time "$bin" HIMMEL-Pipeline-FetchHealth) || return 1
    hv=$(_cron_entry_time "$bin" HIMMEL-Pipeline-Harvest) || return 1
    sy=$(_cron_entry_time "$bin" HIMMEL-Pipeline-Synthesize) || return 1
    he=$(_cron_entry_time "$bin" HIMMEL-Pipeline-Health) || return 1
    [ "${fh#* }" = "*" ] && [ "${hv#* }" = "*" ] && [ "${sy#* }" = "*" ] || return 1
    hdow="${he#* }"
    case "$hdow" in
        '*') d=DAILY ;; 0|7) d=SUN ;; 1) d=MON ;; 2) d=TUE ;; 3) d=WED ;; 4) d=THU ;; 5) d=FRI ;; 6) d=SAT ;;
        *) return 1 ;;
    esac
    hm=$(_runner_flag_value "$dir/pipeline-harvest.sh" 's/.* --model \([^ ]*\) .*/\1/p') || return 1
    sm=$(_runner_flag_value "$dir/pipeline-synthesize.sh" 's/.* --model \([^ ]*\) .*/\1/p') || return 1
    lm=$(_runner_flag_value "$dir/pipeline-health.sh" 's/.* --model \([^ ]*\) .*/\1/p') || return 1
    feed=$(_runner_flag_value "$dir/pipeline-harvest.sh" 's/.*nightly-feeds .* --cap \([0-9]*\).*/\1/p') || return 1
    prom=$(_runner_flag_value "$dir/pipeline-synthesize.sh" 's/.*nightly-promote .* --limit \([0-9]*\).*/\1/p') || return 1
    act=$(_runner_flag_value "$dir/pipeline-synthesize.sh" 's/.*nightly-actions .* --limit \([0-9]*\).*/\1/p') || return 1
    ig=$(_runner_flag_value "$dir/pipeline-harvest.sh" 's/.*ig-media-enrich\\ --limit\\ \([0-9]*\)\\ .*/\1/p') || return 1
    xm=$(_runner_flag_value "$dir/pipeline-harvest.sh" 's/.*x-media-enrich\\ --limit\\ \([0-9]*\)\\ .*/\1/p') || return 1
    vault=$(_runner_flag_value "$dir/pipeline-harvest.sh" 's/^[[:space:]]*cd \([^ ]*\) || .*/\1/p') || return 1
    if [ "${sy% *}" = 03:00 ] && [ "$(cadence_runner_stamp "$dir")" -lt 34 ]; then
        echo "Re-arming moves synthesis from 03:00 to 03:05. If 03:00 was deliberate, re-arm afterward with --synth-time 03:00." >&2
        sy="03:05 *"
    fi
    printf '%s\n' --force --fetch-health-time "${fh% *}" --harvest-time "${hv% *}" --synth-time "${sy% *}" \
        --health-day "$d" --health-time "${he% *}" --harvest-model "$hm" --synth-model "$sm" --health-model "$lm" \
        --feed-cap "$feed" --promote-limit "$prom" --actions-limit "$act" --ig-limit "$ig" --x-media-limit "$xm" --vault "$vault"
}

_time_only_rearm_args() {
    local e
    e=$(_cron_entry_time "$1" "$2") || return 1
    [ "${e#* }" = "*" ] || return 1
    printf '%s\n' --force --time "${e% *}"
}

_driftfix_rearm_args() {
    local bin="${DRIFTFIX_CRONTAB:-crontab}" d r m
    d=$(_cron_entry_time "$bin" HIMMEL-DriftFix) || return 1
    r=$(_cron_entry_time "$bin" HIMMEL-ForkResync) || return 1
    [ "${d#* }" = "*" ] && [ "${r#* }" = "*" ] || return 1
    m=$(_runner_flag_value "$1/drift-fix.sh" 's/.* --model \([^ ]*\) .*/\1/p') || return 1
    printf '%s\n' --force --time "${d% *}" --resync-time "${r% *}" --model "$m"
}

_cadence_rearm_args() {
    local label="$1" bat_dir="$2" flags="$3" f
    case "$label" in
        steering-cull-cadence) _steering_cull_rearm_args "$bat_dir" ;;
        clip-relevance-cadence) return 1 ;;
        pipeline-cadence) _pipeline_rearm_args "$bat_dir" ;;
        drift-fix-cadence) _driftfix_rearm_args "$bat_dir" ;;
        qmd-cadence) _time_only_rearm_args "${QMD_CADENCE_CRONTAB:-crontab}" HIMMEL-Qmd-Reindex ;;
        upstream-watch-cadence) _time_only_rearm_args "${UPSTREAMWATCH_CRONTAB:-crontab}" HIMMEL-UpstreamWatch ;;
        graph-choices-cadence) _time_only_rearm_args "${GRAPH_CHOICES_CRONTAB:-crontab}" HIMMEL-GraphChoices ;;
        *) for f in $flags; do printf '%s\n' "$f"; done ;;
    esac
}

_cadence_paused() {
    local bin tag
    case "$1" in
        pipeline-cadence) bin="${PIPELINE_CRONTAB:-crontab}"; tag=HIMMEL-Pipeline- ;;
        qmd-cadence) bin="${QMD_CADENCE_CRONTAB:-crontab}"; tag=HIMMEL-Qmd- ;;
        upstream-watch-cadence) bin="${UPSTREAMWATCH_CRONTAB:-crontab}"; tag=HIMMEL-UpstreamWatch ;;
        graph-choices-cadence) bin="${GRAPH_CHOICES_CRONTAB:-crontab}"; tag=HIMMEL-GraphChoices ;;
        steering-cull-cadence) bin="${STEERING_CULL_CRONTAB:-crontab}"; tag=HIMMEL-SteeringCull ;;
        clip-relevance-cadence) bin="${CLIP_RELEVANCE_CRONTAB:-crontab}"; tag=HIMMEL-ClipRelevance ;;
        *) return 1 ;;
    esac
    "$bin" -l 2>/dev/null | grep -F -- "# $tag" | grep '^[[:space:]]*#' >/dev/null
}

report_cadence_stale() {
    local mode="${1:-check}" label bat_dir script flags rearm ver uh arm_root out arm_rc steer a
    local -a args
    uh="$(cadence_user_home)"
    arm_root="${HIMMEL_REARM_ROOT:-$ROOT}"
    while IFS='|' read -r label bat_dir script flags; do
        [ -n "$label" ] || continue
        ver="$(CADENCE_RUNNER_BASENAMES="$CADENCE_RUNNER_BASENAMES graph-choices" cadence_runner_stamp "$bat_dir")" || continue
        [ "$ver" -lt "$CADENCE_RUNNER_FORMAT_VERSION" ] || continue
        rearm="bash $script arm $flags"
        if [ "$mode" = "apply" ]; then
            args=()
            steer=$(_cadence_rearm_args "$label" "$bat_dir" "$flags") || steer=""
            while IFS= read -r a; do [ -z "$a" ] || args+=("$a"); done <<<"$steer"
            if [ "${#args[@]}" -gt 0 ]; then
                if out=$(bash "$arm_root/$script" arm "${args[@]}" 2>&1); then arm_rc=0; else arm_rc=$?; fi
                echo ""
                if [ "$arm_rc" -eq 0 ]; then
                    echo "==> $label runners were STALE (format v$ver < v$CADENCE_RUNNER_FORMAT_VERSION) — re-armed"
                    echo "    $(_last_line_trimmed "$(printf '%s\n' "$out" | grep -v '^[=-]*$' || true)")"
                    continue
                fi
                echo "==> $label runners are STALE (format v$ver < v$CADENCE_RUNNER_FORMAT_VERSION) — re-arm failed (rc $arm_rc): $(_last_line_trimmed "$out")"
                echo "    re-arm by hand:"
                echo "        $rearm"
                continue
            fi
        fi
        echo ""
        echo "==> $label runners are STALE (format v$ver < v$CADENCE_RUNNER_FORMAT_VERSION)"
        echo "    Armed before a runner-format change — re-arm to pick up the new format:"
        echo "        $rearm"
        ! _cadence_paused "$label" || echo "    This job is paused on purpose in the crontab. The command above would switch it on."
    done <<EOF
pipeline-cadence|${PIPELINE_BAT_DIR:-$uh/.claude/pipeline-cadence}|scripts/luna/pipeline-cadence.sh|--force
graphmap-cadence|${GRAPHMAP_BAT_DIR:-$uh/.claude/graphmap-cadence}|scripts/luna/graphmap-cadence.sh|--rewrite-armed
qmd-cadence|${QMD_CADENCE_BAT_DIR:-$uh/.claude/qmd-cadence}|scripts/luna/qmd-cadence.sh|--force
upstream-watch-cadence|${UPSTREAMWATCH_BAT_DIR:-$uh/.claude/upstream-watch-cadence}|scripts/upstreams/upstream-watch-cadence.sh|--force
graph-choices-cadence|${GRAPH_CHOICES_BAT_DIR:-$uh/.claude/graph-choices-cadence}|scripts/graphify/graph-choices-cadence.sh|--force
steering-cull-cadence|${STEERING_CULL_RUNNER_DIR:-$uh/.claude/steering-cull-cadence}|scripts/cleanup/steering-cull-cadence.sh|--force --proposal-dir <dir> [--chief <name>] [--backend <b>]
clip-relevance-cadence|${CLIP_RELEVANCE_RUNNER_DIR:-$uh/.claude/clip-relevance-cadence}|scripts/luna/clip-relevance-cadence.sh|--force [--day <0-6>] [--time <HH:MM>] [--note-dir <dir>]
drift-fix-cadence|${DRIFTFIX_BAT_DIR:-$uh/.claude/drift-fix-cadence}|scripts/upstreams/drift-fix-cadence.sh|--force [--time <HH:MM>] [--resync-time <HH:MM>] [--model <name>]
EOF
    return 0
}

report_guardrail_block() {
    local block="$ROOT/scripts/hooks/guardrail-block.mjs" status
    echo ""
    echo "==> guardrail-mode block"
    if ! command -v node >/dev/null 2>&1; then echo "    skip: node not on PATH."; return 0; fi
    if [ ! -f "$block" ]; then echo "    skip: guardrail-block.mjs not found."; return 0; fi
    status=$(node "$block" status 2>/dev/null || echo "unknown")
    echo "    $status"
    case "$status" in
        *guardrail-mode=global*node-resolves=no*)
            echo "    ⚠ global mode but the baked node path no longer resolves — re-sync:"
            echo "        bash scripts/setup-hooks.sh --guardrail-mode global --yes" ;;
    esac
    return 0
}

DRIFT_CONVERGE_IDS="pre-commit-hooks qmd-index"
DRIFT_LINES=""

_drift_ctl() {
    if [ -n "${HIMMEL_DRIFT_CTL:-}" ]; then "$HIMMEL_DRIFT_CTL" "$@"
    else node "$ROOT/scripts/himmelctl/bin.js" "$@"; fi
}

_drift_rows() {
    node -e '
const r = JSON.parse(require("fs").readFileSync(0, "utf8"));
if (!r || !Array.isArray(r.items)) process.exit(1);
for (const i of r.items) {
  const bad = i.severity === "red" || i.severity === "degraded";
  const armedOff = i.id === "graphmap-cadence" && i.desired === false && i.actual === "present";
  if (!bad && !armedOff) continue;
  if (i.project != null && (typeof i.project !== "string" || !require("path").isAbsolute(i.project) || /[\x00-\x1f\x7f]/.test(i.project))) {
    console.log("invalid-project\tred\t-\tinvalid project path");
    continue;
  }
  console.log([i.id, armedOff ? "armed-off" : i.severity, i.project || "-", String(i.detail || "").replace(/\s+/g, " ").slice(0, 240)].join("\t"));
}' 2>/dev/null | if skipped hermes; then sed '/^hermes-/d'; else cat; fi
}

_drift_ctl_leaving_hermes() {
    if skipped hermes; then
        HERMES_HOME=/nonexistent/himmel-hermes-left-out HERMES_PY='' _drift_ctl "$@"
    else
        _drift_ctl "$@"
    fi
}

_qmd_swap_held() {
    local d="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/embed-swap.lock" pid
    [ -d "$d" ] || return 1
    [ "$(cat "$d/role" 2>/dev/null)" = "swap" ] || return 1
    pid="$(cat "$d/pid" 2>/dev/null)" || pid=""
    case "$pid" in
        ''|*[!0-9]*) [ -z "$(find "$d" -maxdepth 0 -mmin +1 2>/dev/null)" ] ;;
        *) kill -0 "$pid" 2>/dev/null ;;
    esac
}

_drift_add() { DRIFT_LINES="${DRIFT_LINES}$1
        remedy: $2
"; }

_codex_unregistered() {
    local out rc=0; out="$(bash "$1" 2>/dev/null)" || rc=$?
    case "$out" in *plugin-unregistered*) return 0 ;; *plugin-presence-unchecked*) return 2 ;; esac
    [ "$rc" -eq 0 ] && return 1
    [ "$rc" -eq 1 ] && case "$out" in *"WARN "*) return 1 ;; esac
    return 2
}

prefetch_drift() {
    [ -n "$UPD_FIFO_DIR" ] && command -v node >/dev/null 2>&1 || return 0
    _drift_ctl_leaving_hermes status --json > "$UPD_FIFO_DIR/drift" 2>/dev/null 8>&- 9>&- &
    DRIFT_PID=$!
}

report_drift() {
    local mode="${1:-apply}" json rows id sev detail
    DRIFT_LINES=""
    echo ""
    echo "==> installer drift"
    if ! command -v node >/dev/null 2>&1; then
        echo "    skip: node not on PATH."; return 0
    fi
    ! skipped hermes || echo "    warn: hermes is left out of this drift read because of --skip hermes."
    local status_rc=0
    if [ -n "${DRIFT_PID:-}" ]; then
        wait "$DRIFT_PID" || status_rc=$?
        DRIFT_PID=""
        json="$(cat "$UPD_FIFO_DIR/drift")" || status_rc=$?
    else
        json="$(_drift_ctl_leaving_hermes status --json 2>/dev/null)" || status_rc=$?
    fi
    if [ "$status_rc" -eq 0 ] && rows="$(printf '%s' "$json" | _drift_rows)"; then
        [ "$mode" != apply ] || UPD_DRIFT_RAN=1
        printf '%s' "$json" | node -e 'const r = JSON.parse(require("fs").readFileSync(0, "utf8"));
for (const p of r.gone || []) console.log("    not checked: the recorded project " + p + " is gone");' 2>/dev/null || true
        local pending="$rows" converged="" swap_held=0
        for id in $DRIFT_CONVERGE_IDS; do
            grep -q "^$id	" <<< "$rows" || continue
            if [ "$id" = "qmd-index" ] && _qmd_swap_held; then
                echo "    not converging qmd-index: an embed-model swap holds the qmd lock"
                swap_held=1
                continue
            fi
            if [ "$mode" = "check" ]; then
                echo "    would converge $id: himmelctl ensure --items $id --yes"
                continue
            fi
            echo "    converging $id: himmelctl ensure --items $id --yes"
            local project
            while IFS= read -r project; do
                ( [ "$project" = "-" ] || cd "$project" || exit 1
                  _drift_ctl_leaving_hermes ensure --items "$id" --yes </dev/null >/dev/null 2>&1 ) || true
            done < <(awk -F '\t' -v id="$id" '$1 == id { print $3 }' <<< "$pending")
            local rejson renew
            if rejson="$(_drift_ctl_leaving_hermes status --json 2>/dev/null)" && renew="$(printf '%s' "$rejson" | _drift_rows)"; then
                pending="$renew"
                if grep -q "^$id	" <<< "$pending"; then
                    echo "    $id still drifted after ensure" >&2
                else
                    echo "    converged $id"
                    converged="$converged $id"
                fi
            else
                echo "    $id: re-check after ensure failed — not claiming convergence" >&2
            fi
        done
        while IFS="$(printf '\t')" read -r id sev project detail; do
            local in_project=""
            if [ -n "$project" ] && [ "$project" != "-" ]; then
                in_project="cd $(printf '%q' "$project") && "
                detail="$project: $detail"
            fi
            [ -n "$id" ] || continue
            if [ "$sev" = "armed-off" ]; then
                if [ "$mode" = "check" ]; then
                    echo "    would disarm graphmap-cadence (armed, but the install profile says off)"
                else
                    echo "    disarming graphmap-cadence (armed, but the install profile says off)"
                    bash "$ROOT/scripts/luna/graphmap-cadence.sh" disarm >/dev/null 2>&1 \
                        || _drift_add "graphmap-cadence: armed but the profile says off; disarm failed" "bash scripts/luna/graphmap-cadence.sh disarm"
                fi
                continue
            fi
            case " $DRIFT_CONVERGE_IDS " in *" $id "*)
                [ "$mode" = "check" ] && ! { [ "$id" = "qmd-index" ] && [ "$swap_held" = 1 ]; } && continue ;;
            esac
            case "$id" in
                invalid-project) _drift_add "$detail" "check the recorded path with himmelctl projects --json" ;;
                qmd-daemon) _drift_add "$id ($sev): $detail" "himmelctl status --items qmd-daemon" ;;
                qmd-index) if [ "$swap_held" = 1 ]; then
                        _drift_add "$id ($sev): $detail (not converged: an embed-model swap holds the qmd lock)" "wait for qmd-embed-model.sh swap to finish, then: himmelctl ensure --items qmd-index"
                    else
                        _drift_add "$id ($sev): $detail" "himmelctl status --items $id  (then: himmelctl ensure --items $id)"
                    fi ;;
                luna-sources) _drift_add "$id ($sev): $detail" "ensure cannot fix credentials — repair the source itself (re-auth), then: himmelctl status --items $id" ;;
                *)            _drift_add "$id ($sev): $detail" "${in_project}himmelctl status --items $id  (then: himmelctl ensure --items $id)" ;;
            esac
        done <<EOF
$pending
EOF
    else
        echo "    skip: himmelctl status --json unavailable (no install profile? run himmelctl install)."
    fi

    local key
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        _drift_add "leaked git config $key in the repo local config (no himmel installer writes it)" "git -C $ROOT config --local --unset-all $key"
    done <<EOF
$(git -C "$ROOT" config --local --name-only --get-regexp '^url\..*\.insteadof$' 2>/dev/null || true)
EOF

    local health="$ROOT/scripts/codex/startup-health.sh" cinstaller="$ROOT/scripts/codex/install-himmel-codex.sh"
    local hrc=1
    if [ -f "$health" ] && { [ -n "${CODEX_BIN:-}" ] && [ -x "${CODEX_BIN:-}" ] || command -v codex >/dev/null 2>&1; }; then
        hrc=0; _codex_unregistered "$health" || hrc=$?
    fi
    if [ "$hrc" -eq 2 ]; then
        _drift_add "codex registration indeterminate (startup-health failed without a plugin verdict)" "bash scripts/codex/startup-health.sh, then: bash scripts/codex/install-himmel-codex.sh if it reports plugin-unregistered"
    elif [ "$hrc" -eq 0 ]; then
        if skipped codex; then
            _drift_add "codex plugin-unregistered, left as it is: asked for with --skip codex" "bash scripts/codex/install-himmel-codex.sh, then restart codex"
        elif [ "$mode" = "check" ]; then
            echo "    would run scripts/codex/install-himmel-codex.sh (codex plugin-unregistered)"
        elif codex_must_wait; then
            codex_waits
            _drift_add "codex plugin-unregistered, left as it is: $CODEX_WAIT" "the next update tries again"
        else
            echo "    codex plugin-unregistered — running scripts/codex/install-himmel-codex.sh"
            if [ -f "$cinstaller" ]; then bash "$cinstaller" >/dev/null 2>&1 || true; fi
            local crc=0; _codex_unregistered "$health" || crc=$?
            case "$crc" in
                0) _drift_add "codex plugin-unregistered persists after install-himmel-codex.sh" "bash scripts/codex/install-himmel-codex.sh, then restart codex" ;;
                1) echo "    converged codex plugin registration" ;;
                *) _drift_add "codex registration not verified after install-himmel-codex.sh (startup-health failed without a plugin verdict)" "bash scripts/codex/startup-health.sh, then restart codex" ;;
            esac
        fi
    fi

    local mrc="$ROOT/scripts/handover/morning-report-cadence.sh" mout mrc_rc=0
    if [ -f "$mrc" ]; then
        if [ "$mode" = "check" ]; then
            echo "    would run: bash scripts/handover/morning-report-cadence.sh arm --auto"
        else
            mout="$(bash "$mrc" arm --auto 2>&1)" || mrc_rc=$?
            case "$mrc_rc" in
                0) echo "    morning-report cadence: ${mout##*$'\n'}" ;;
                5) echo "    morning-report cadence: skipped, no handover root" ;;
                *) _drift_add "morning-report cadence could not be armed: $(printf '%s' "$mout" | tail -n 1)" "bash scripts/handover/morning-report-cadence.sh arm" ;;
            esac
        fi
    fi

    if [ -z "$DRIFT_LINES" ]; then
        echo "    no unconverged drift."
        return 0
    fi
    echo ""
    echo "================================================================"
    echo "==> DRIFT — needs attention (NOT auto-fixed)"
    printf '%s' "$DRIFT_LINES" | sed 's/^\([^ ]\)/    ✗ \1/'
    echo "================================================================"
    return 0
}


_user_records() {
    [ -f "$ROOT/scripts/himmelctl/lib/state.js" ] && command -v node >/dev/null 2>&1 || return 1
    node "$ROOT/scripts/himmelctl/lib/state.js" user-records "$1"
}

_listed_projects() {
    [ -f "$ROOT/scripts/himmelctl/lib/state.js" ] && command -v node >/dev/null 2>&1 || return 0
    node "$ROOT/scripts/himmelctl/lib/state.js" list-targets --json | jq -r '.[].path' | tr -d '\r'
}

rewire_statusline() {
    local settings="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
    local dir

    echo ""
    echo "==> statusLine re-wire (hud migration)"
    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH (cannot inspect statusLine)."
        return 0
    fi
    if _user_records wiring-statusline; then
        _rewire_statusline_file "$settings"
    else
        echo "    wiring-statusline is not recorded at user scope — the user file is not written."
    fi
    while IFS= read -r dir; do
        [ -n "$dir" ] && [ -f "$dir/.claude/settings.local.json" ] || continue
        _rewire_statusline_file "$dir/.claude/settings.local.json"
    done <<EOF
$(_listed_projects)
EOF
    return 0
}

retire_map_program() {
    local script="$ROOT/scripts/cleanup/retire-map-program.mjs" dir dirs=("$ROOT/.claude/settings.local.json")
    [ -f "$script" ] && command -v node >/dev/null 2>&1 || return 0
    while IFS= read -r dir; do
        [ -z "$dir" ] || [ "$dir" -ef "$ROOT" ] || dirs+=("$dir")
    done <<EOF
$(_listed_projects)
EOF
    node "$script" "$@" "${dirs[@]}"
}

_rewire_statusline_file() {
    local settings="$1"
    local match_re='marketplace/plugins/claude-hud/dist/index[.]js|scripts/(statusline/bin/statusline|where-are-we/statusline)[.]sh'
    local cur lib="$ROOT/scripts/lib/wire-statusline.sh"

    if [ ! -f "$settings" ]; then
        echo "    skip: settings file not found ($settings)."
        return 0
    fi
    if ! jq -e . "$settings" >/dev/null 2>&1; then
        echo "    skip: settings file is not valid JSON ($settings)."
        return 0
    fi

    cur=$(jq -r '.statusLine.command? // ""' "$settings" 2>/dev/null || printf '')
    if ! printf '%s' "$cur" | grep -Eq "$match_re"; then
        echo "    skip: statusLine not himmel-wired — leaving it alone."
        return 0
    fi
    if [ ! -f "$lib" ]; then
        echo "    skip: wire-statusline.sh not found ($lib)."
        return 0
    fi
    if ! command -v node >/dev/null 2>&1; then
        echo "    skip: node not on PATH — leaving the bash statusLine bar in place."
        return 0
    fi

    # shellcheck source=lib/wire-statusline.sh
    # shellcheck disable=SC1090,SC1091
    if ! . "$lib"; then
        echo "    warn: could not load wire-statusline.sh (non-fatal)." >&2
        return 0
    fi
    if ! wire_statusline "$settings" "$ROOT"; then
        echo "    warn: statusLine re-wire failed (non-fatal) — run bash scripts/lib/wire-statusline.sh manually if needed." >&2
    fi
    return 0
}
reconcile_plugins() {
    local mode="$1"
    local script="$ROOT/scripts/machine-setup/reconcile-enabled-plugins.sh"
    local settings="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
    echo ""
    echo "==> lean plugin-set reconcile"
    if [ ! -f "$script" ]; then
        echo "    skip: reconcile-enabled-plugins.sh not found ($script)."
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH (cannot reconcile plugin set)."
        return 0
    fi
    local apply=0
    case "${HIMMEL_RECONCILE_PLUGINS:-}" in 1|all|true|yes) apply=1 ;; esac
    local do_apply=0
    [ "$mode" = "apply" ] && [ "$apply" -eq 1 ] && do_apply=1
    if [ "$do_apply" -eq 1 ]; then
        bash "$script" --settings "$settings" \
            || echo "    warn: plugin-set reconcile failed (non-fatal) — run bash scripts/machine-setup/reconcile-enabled-plugins.sh yourself." >&2
    else
        bash "$script" --dry-run --settings "$settings" \
            || echo "    warn: plugin-set reconcile failed (non-fatal) — run bash scripts/machine-setup/reconcile-enabled-plugins.sh yourself." >&2
    fi
    if [ "$do_apply" -eq 0 ] && [ "$mode" = "apply" ]; then
        echo "    (warn-only: set HIMMEL_RECONCILE_PLUGINS=1 to have /himmel-ops:himmel-update enforce the lean floor;"
        echo "     or apply once now: bash scripts/machine-setup/reconcile-enabled-plugins.sh)"
    fi
    return 0
}

offer_retired_plugin_removal() {
    local mode="$1"
    local script="$ROOT/scripts/machine-setup/remove-retired-plugin.sh"
    [ -f "$script" ] || return 0
    if [ "$mode" = apply ]; then
        if [ "$UPD_TTY_OUT" = 1 ] && [ -t 0 ] && { : >&8; } 2>/dev/null; then
            bash "$script" >&8 || true
        else
            bash "$script" || true
        fi
    else
        bash "$script" --advisory-only || true
    fi
    return 0
}

report_pending_migrations() {
    (
        local mode="${1:-check}"
        load_dotenv HANDOVER_DIR LUNA_VAULT_PATH 2>/dev/null || true
        local timer="$ROOT/scripts/lib/timeout-bin.sh" out=""
        [ -r "$timer" ] || exit 0
        # shellcheck source=lib/timeout-bin.sh
        . "$timer" 2>/dev/null
        [ -n "${_TIMEOUT_BIN:-}" ] || exit 0

        # shellcheck disable=SC2016 # Expansion belongs to the bounded child shell.
        "$_TIMEOUT_BIN" -k 1 3 bash -c '
            helper="$1/scripts/lib/handover-path.sh"
            script="$1/marketplace/plugins/handover/scripts/migrate-v1-to-v2.sh"
            [ -r "$helper" ] && [ -r "$script" ] || exit 0
            . "$helper" # read-sink-ok: path is built from the checkout ROOT, not operator input
            state=$(handover_root) || exit 0
            [ "${state##*/}" = handovers ] || exit 0
            for user in "$state"/*/; do
                [ -r "$user" ] && [ -x "$user" ] || continue
                slug=${user%/}; slug=${slug##*/}
                out=$(bash "$script" --root "${state%/*}" --user "$slug" --dry-run) || continue
                if grep -q "^  rename:" <<< "$out"; then
                    printf "handover migration needed: %s (%s); preview: bash %q --root %q --user %q --dry-run\n" \
                        "$state" "$slug" "$script" "${state%/*}" "$slug"
                fi
            done
        ' _ "$ROOT" 2>/dev/null || true

        # shellcheck disable=SC2016 # Expansion belongs to the bounded child shell.
        "$_TIMEOUT_BIN" -k 1 10 bash -c '
            helper="$1/scripts/lib/handover-path.sh"
            script="$1/scripts/handover/move-renamed-dirs.sh"
            [ -r "$helper" ] && [ -r "$script" ] || exit 0
            . "$helper" # read-sink-ok: path is built from the checkout ROOT, not operator input
            state=$(handover_root) || exit 0
            [ -d "$state" ] || exit 0
            for slice in M W; do
                rc=0
                bash "$script" --slice "$slice" --handover-root "$state" --check >/dev/null || rc=$?
                [ "$rc" = 1 ] || continue
                printf "handover directory-rename migration needed: %s; preview: bash %q --slice %s --handover-root %q --dry-run\n" \
                    "$state" "$script" "$slice" "$state"
            done
        ' _ "$ROOT" 2>/dev/null || true

        # shellcheck disable=SC2016 # Expansion belongs to the bounded child shell.
        "$_TIMEOUT_BIN" -k 1 5 bash -c '
            script="$1/scripts/setup/migrate-renamed-names.py"
            [ -r "$script" ] && command -v python3 >/dev/null 2>&1 || exit 0
            for f in "$1/.env" "$HOME/.claude/settings.json" "$HOME/.claude/settings.local.json" "$1/.claude/settings.local.json"; do
                [ -f "$f" ] || continue
                rc=0
                python3 -I "$script" --check "$f" >/dev/null || rc=$?
                [ "$rc" = 1 ] || continue
                printf "renamed-names migration needed: %s; preview: python3 %q --dry-run %q\n" "$f" "$script" "$f"
            done
        ' _ "$ROOT" 2>/dev/null || true

        # shellcheck disable=SC2016
        "$_TIMEOUT_BIN" -k 1 10 bash -c '
            helper="$1/scripts/lib/handover-path.sh"
            script="$1/scripts/setup/migrate-renamed-names.py"
            [ -r "$helper" ] && [ -r "$script" ] && command -v python3 >/dev/null 2>&1 || exit 0
            . "$helper" # read-sink-ok: path is built from the checkout ROOT, not operator input
            state=$(handover_root) || exit 0
            [ -d "$state" ] || exit 0
            if [ "$2" != apply ]; then
                n=$(find "$state" -name "*.fleet.json" -type f -exec python3 -I "$script" --check {} + | wc -l | tr -d " ")
                [ "$n" -gt 0 ] || exit 0
                printf "renamed-names migration needed: %s fleet manifests under %s; preview: find %q -name %q -type f -exec python3 -I %q --dry-run {} +\n" \
                    "$n" "$state" "$state" "*.fleet.json" "$script"
                exit 0
            fi
            rc=0
            backups="$HOME/.himmel/state/renamed-names-backups/$(date -u +%Y%m%dT%H%M%SZ)"
            res=$(find "$state" -name "*.fleet.json" -type f -exec python3 -I "$script" --apply --backup-dir "$backups" --relative-to "$state" {} + 2>&1) || rc=$?
            printf "%s\n" "$res" | grep -F "; skipped" | sed "s/^/    warn: /"
            n=$(printf "%s\n" "$res" | grep -c "^rewrote ")
            [ "$n" -eq 0 ] || printf "renamed-names: migrated %s fleet manifests under %s; the originals are in %s\n" "$n" "$state" "$backups"
            [ "$rc" -eq 0 ] || printf "    warn: the fleet manifest migration failed (rc %s, non-fatal); preview: find %q -name %q -type f -exec python3 -I %q --dry-run {} +\n" \
                "$rc" "$state" "*.fleet.json" "$script"
            exit 0
        ' _ "$ROOT" "$mode" 2>/dev/null || { [ "$mode" != apply ] || echo "    warn: the fleet manifest migration did not finish (non-fatal); run the update again"; }

        local vault="${LUNA_VAULT_PATH:-}"
        local script="$ROOT/marketplace/plugins/obsidian-triage/tools/migrate-clip-lifecycle.mjs"
        [ -n "$vault" ] && [ -r "$vault" ] && [ -x "$vault" ] && [ -r "$script" ] || exit 0
        command -v node >/dev/null 2>&1 || exit 0
        if out=$("$_TIMEOUT_BIN" -k 1 3 node "$script" "$vault" --dry-run 2>/dev/null); then
            if grep -q '^PLAN ' <<< "$out"; then
                printf 'clip-lifecycle migration needed: %s; preview: node %q %q --dry-run\n' "$vault" "$script" "$vault"
            fi
        fi
    ) || true
    return 0
}

run_env_migration() {
    local script="$ROOT/scripts/setup/migrate-env.sh" envfile="$ROOT/.env" out rc=0
    [ -f "$script" ] || return 0
    echo ""
    echo "==> .env migration"
    out=$(bash "$script" --dry-run --env "$envfile" 2>&1) || rc=$?
    local full=0 owed
    if [ "$UPD_FULL" = 1 ] || [ "$UPD_VERBOSE" = 1 ]; then full=1; fi
    case "$rc:$out" in
        0:*"scrub only: "*)
            owed=${out#*"scrub only: "}; owed=${owed%% *}
            STATUS_env_migration="up-to-date"; DETAIL_env_migration="nothing to move; backup cleanup owed"
            if [ "$full" = 1 ]; then
                printf '%s\n' "$out" | sed 's/^/    /'
            else
                printf '%s\n' "$out" | grep -F 'WARN the quote opened' | sed 's/^/    /'
                printf '    backup cleanup owed: %s file(s) still hold secret lines — when ready: bash %q -y\n' "$owed" "$script"
            fi
            return 0 ;;
        0:*"nothing to move"*)
            case "$out" in
                *"WARN no keyring backend"*)
                    STATUS_env_migration="incomplete"; DETAIL_env_migration="no unlocked keyring: secrets not moved to a keyring; see the WARN above" ;;
                *)
                    STATUS_env_migration="up-to-date"
                    [ "$full" = 1 ] || out=$(printf '%s\n' "$out" | grep -F 'WARN the quote opened') || return 0 ;;
            esac ;;
        0:*"dry run: nothing written"*)
            STATUS_env_migration="pending"; DETAIL_env_migration="apply: bash scripts/setup/migrate-env.sh -y" ;;
        0:*) ;;
        *)
            printf '%s\n' "$out" | sed 's/^/    /'
            STATUS_env_migration="failed"; DETAIL_env_migration=".env unchanged; see the report above"
            return 1 ;;
    esac
    if [ "$1" != apply ] || [ "$STATUS_env_migration" != pending ]; then
        printf '%s\n' "$out" | sed 's/^/    /'
        return 0
    fi
    rc=0
    bash "$script" --env "$envfile" || rc=$?
    case "$rc" in
        0) STATUS_env_migration="updated"; DETAIL_env_migration="backup in ~/.himmel/env-backups; remove it once happy" ;;
        3) ;;
        4) STATUS_env_migration="incomplete"; DETAIL_env_migration="no unlocked keyring: secrets not moved to a keyring; see the WARN above" ;;
        *)
            STATUS_env_migration="failed"; DETAIL_env_migration="see the report above for .env and its backup"
            return 1 ;;
    esac
    return 0
}

sync_agy_profiles() {
    local file="${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json" script="$ROOT/scripts/t3/antigravity-profiles.sh" out rc=0 names ready sep p
    if [ ! -f "$script" ]; then
        echo "==> Antigravity profiles: skipped (scripts/t3/antigravity-profiles.sh is not in this checkout)"
        STATUS_agy_profiles="skipped"; DETAIL_agy_profiles="script missing"
        return 0
    fi
    bash "$script" --flag-on >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) ;;
        1)
            echo "==> Antigravity profiles: skipped (flag agy_design_profile is off)"
            STATUS_agy_profiles="skipped"; DETAIL_agy_profiles="flag agy_design_profile is off"
            return 0 ;;
        *)
            echo "==> Antigravity profiles: failed (flag agy_design_profile has a bad value or its reader cannot load; want 1, 0, on or off)"
            STATUS_agy_profiles="failed"; DETAIL_agy_profiles="bad agy_design_profile value or an unreadable flag reader; see scripts/lib/flags.sh"
            return 1 ;;
    esac
    rc=0
    if [ ! -f "$file" ]; then
        echo "==> Antigravity profiles: skipped (T3 Code not installed: no settings file)"
        STATUS_agy_profiles="skipped"; DETAIL_agy_profiles="T3 Code not installed"
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "==> Antigravity profiles: skipped (jq is not on PATH)"
        STATUS_agy_profiles="skipped"; DETAIL_agy_profiles="jq missing"
        return 0
    fi
    echo ""
    echo "==> Antigravity profiles"
    out=$(bash "$script" --apply 2>&1) || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    if [ "$rc" -ne 0 ]; then
        STATUS_agy_profiles="failed"; DETAIL_agy_profiles="see the report above; no instance is added for a home that did not pass"
        return 1
    fi
    if ! names=$(bash "$script" --list 2>&1); then
        printf '%s\n' "$names" | sed 's/^/    /'
        STATUS_agy_profiles="failed"; DETAIL_agy_profiles="the profile list could not be read; see the report above"
        return 1
    fi
    ready=""
    for p in $names; do
        if bash "$script" --check --profile "$p" >/dev/null 2>&1; then ready="$ready $p"; else echo "    antigravity_$p is not ready (run --check --profile $p to see why); no allowlist line for it"; fi
    done
    if [ -n "$ready" ]; then
        echo "    add these ids to the .t3.instance_narrow array in ~/.himmel/config.json (himmel never writes that file):"
        sep=""
        for p in $ready; do printf '%s      "antigravity_%s"' "$sep" "$p"; sep=$',\n'; done
        echo ""
    fi
    case "$out" in
        *WROTE*|*LOGIN-LINKED*) STATUS_agy_profiles="updated"; DETAIL_agy_profiles="homes set up; paste the allowlist lines above" ;;
        *) STATUS_agy_profiles="up-to-date"; DETAIL_agy_profiles="every profile home already set up" ;;
    esac
    return 0
}

sync_t3_providers() {
    local file="${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json" out rc=0
    if [ ! -f "$file" ]; then
        echo "==> T3 provider instances: skipped (T3 Code not installed: no settings file)"
        STATUS_t3_providers="skipped"; DETAIL_t3_providers="T3 Code not installed"
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "==> T3 provider instances: skipped (jq is not on PATH)"
        STATUS_t3_providers="skipped"; DETAIL_t3_providers="jq missing"
        return 0
    fi
    echo ""
    echo "==> T3 provider instances"
    out=$(env -u T3_PI_RESOLVER -u T3_PI_PROFILES -u T3_PI_EMPTY_OK bash "$ROOT/scripts/t3/provider-instances.sh" --apply --settings-file "$file" 2>&1) || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    case "$rc:$out" in
        [05]:*"role skills are still stale after refresh"*)
            STATUS_t3_providers="failed"; DETAIL_t3_providers="the shared Codex role skills are still stale; see the report above"
            return 1 ;;
        [05]:*"the role skills refresh waits, because "*)
            STATUS_t3_providers="waiting"; DETAIL_t3_providers="shared Codex role skills are not refreshed; see the report above" ;;
        0:*"refreshed shared Codex role skills"*"(no change)"*)
            STATUS_t3_providers="updated"; DETAIL_t3_providers="refreshed the shared Codex role skills" ;;
        0:*"(no change)"*)
            STATUS_t3_providers="up-to-date"; DETAIL_t3_providers="every profile already has an instance" ;;
        0:*)
            STATUS_t3_providers="updated"; DETAIL_t3_providers="backup beside the settings file; add the new ids to .t3.instance_narrow" ;;
        5:*)
            STATUS_t3_providers="waiting"; DETAIL_t3_providers="$(printf '%s\n' "$out" | sed -n 's/^provider-instances: \(.* waits\{0,1\}, because .*\)$/\1/p')" ;;
        3:*)
            STATUS_t3_providers="failed"; DETAIL_t3_providers="refused: an instance names a bypass flag; nothing written"
            return 1 ;;
        *)
            STATUS_t3_providers="failed"; DETAIL_t3_providers="settings file unchanged; see the report above"
            return 1 ;;
    esac
    return 0
}

sync_harness_links() {
    local script="$ROOT/scripts/t3/harness-links.sh" out rc=0
    if [ ! -f "$script" ]; then
        echo "==> Harness skill links: skipped (scripts/t3/harness-links.sh is not in this checkout)"
        STATUS_harness_links="skipped"; DETAIL_harness_links="script missing"
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "==> Harness skill links: skipped (jq is not on PATH)"
        STATUS_harness_links="skipped"; DETAIL_harness_links="jq missing"
        return 0
    fi
    echo ""
    echo "==> Harness skill links"
    out=$(bash "$script" --apply 2>&1) || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    if [ "$rc" -ne 0 ]; then
        STATUS_harness_links="failed"; DETAIL_harness_links="see the report above"
        return 1
    fi
    case "$out" in
        *"(no change)"*)
            STATUS_harness_links="up-to-date"
            case "$out" in
                *WARN*|*NEEDS-APPROVAL*)
                    DETAIL_harness_links="no links changed; see warnings above" ;;
                *)
                    DETAIL_harness_links="every set-up harness home already linked" ;;
            esac
            ;;
        *)
            STATUS_harness_links="updated"; DETAIL_harness_links="reconciled skill links in set-up harness homes" ;;
    esac
    return 0
}

sync_tmp_reap() {
    local script="$ROOT/scripts/luna/tmp-reap-cadence.sh" out rc=0
    if [ ! -f "$script" ]; then
        echo "==> Disk temp reaper: skipped (scripts/luna/tmp-reap-cadence.sh is not in this checkout)"
        STATUS_tmp_reap="skipped"; DETAIL_tmp_reap="script missing"
        return 0
    fi
    if [ -f "$ROOT/.git" ]; then
        echo "==> Disk temp reaper: skipped (run from a linked worktree; the hourly job must point at the primary checkout)"
        STATUS_tmp_reap="skipped"; DETAIL_tmp_reap="linked worktree; run from the primary checkout"
        return 0
    fi
    echo ""
    echo "==> Disk temp reaper"
    out=$(bash "$script" arm 2>&1) || rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    case "$rc" in
        0) ;;
        2) STATUS_tmp_reap="skipped"; DETAIL_tmp_reap="$(_last_line_trimmed "$out")"; return 0 ;;
        *) STATUS_tmp_reap="failed"; DETAIL_tmp_reap="see the report above"; return 1 ;;
    esac
    case "$out" in
        *"already armed"*) STATUS_tmp_reap="up-to-date"; DETAIL_tmp_reap="the hourly reaper row is in place" ;;
        *) STATUS_tmp_reap="updated"; DETAIL_tmp_reap="armed the hourly reaper of the disk temp root" ;;
    esac
    return 0
}

run_cron_runner_migration() {
    local mode="$1" newscript="$ROOT/scripts/eval/worker-digest/failure-review-cadence.sh"
    local runner="${FAILREV_RUNNER_DIR:-${HOME:-}/.claude/failure-review-cadence}/failure-review-cadence.sh"
    local cron_bin="${FAILREV_CRONTAB:-crontab}" aliases="$ROOT/scripts/lib/rename-aliases.tsv"
    [ -f "$newscript" ] && [ -f "$runner" ] && [ -r "$aliases" ] || return 0
    command -v "$cron_bin" >/dev/null 2>&1 || return 0

    local line baked vault key live=0 old new moved="" kind rest entry hh mm out rc=0
    line="$(grep -F 'failure-review-cadence.sh' "$runner" | grep -F ' run --vault ' | head -1)" || true
    [ -n "$line" ] || return 0
    rest="${line#* }"
    baked="${rest%% run --vault *}"; baked="${baked//\\/}"
    [ -e "$baked" ] && return 0
    vault="${line#* run --vault }"; vault="${vault% >> \"\$log\" 2>&1}"
    case "$vault" in *' --live') live=1; vault="${vault% --live}" ;; esac
    vault="${vault//\\/}"
    while IFS=$'\t' read -r old new kind _; do
        [ "$kind" = directory ] || continue
        case "$baked" in *"/$old/"*) ;; *) continue ;; esac
        moved="${baked%%"/$old/"*}/$new/${baked#*"/$old/"}"
        [ -f "$moved" ] && break
        moved=""
    done < <(grep -v '^#' "$aliases")
    [ -n "$moved" ] || return 0

    entry="$(LC_ALL=C "$cron_bin" -l 2>/dev/null | grep -v '^[[:space:]]*#' | grep -E '# HIMMEL-FailureReview$' | head -1)" || true
    [ -n "$entry" ] || return 0
    local dom mon dow
    read -r mm hh dom mon dow _ <<< "$entry"
    [ "$dom $mon $dow" = '* * *' ] || return 0
    [[ "$mm" =~ ^[0-5]?[0-9]$ && "$hh" =~ ^([01]?[0-9]|2[0-3])$ ]] || return 0
    local when; when="$(printf '%02d:%02d' "$((10#$hh))" "$((10#$mm))")"
    local modename=dry-run
    if [ "$live" -eq 1 ]; then modename=live; fi

    echo ""
    echo "==> cron runner migration"
    if [ "$mode" != apply ]; then
        echo "cron runner migration needed: the failure-review runner ($when, $modename) calls a script that moved to scripts/eval/worker-digest; apply: bash scripts/himmel-update.sh"
        STATUS_cron_runner_migration="pending"; DETAIL_cron_runner_migration="the failure review fails every night until re-armed"
        return 0
    fi
    key=""
    if [ "$live" -eq 1 ]; then
        key="$(grep -m1 '^JIRA_PROJECT_KEY=' "$runner" 2>/dev/null)" || true
        key="${key#JIRA_PROJECT_KEY=}"
        if ! [[ "$key" =~ ^[A-Z][A-Z0-9]+$ ]]; then
            STATUS_cron_runner_migration="failed"; DETAIL_cron_runner_migration="live runner has no readable JIRA_PROJECT_KEY; re-arm by hand with arm --force --live"
            return 1
        fi
    fi
    if [ "$live" -eq 1 ]; then
        out="$(JIRA_PROJECT_KEY="$key" bash "$newscript" arm --force --time "$when" --vault "$vault" --live 2>&1)" || rc=$?
    else
        out="$(bash "$newscript" arm --force --time "$when" --vault "$vault" 2>&1)" || rc=$?
    fi
    printf '%s\n' "$out" | sed 's/^/    /'
    if [ "$rc" -ne 0 ]; then
        STATUS_cron_runner_migration="failed"; DETAIL_cron_runner_migration="re-arm failed (exit $rc); see the report above"
        return 1
    fi
    STATUS_cron_runner_migration="updated"; DETAIL_cron_runner_migration="re-armed at $when, $modename routing"
    return 0
}

STATUS_pull="not-attempted";          DETAIL_pull=""
STATUS_marketplace="not-attempted";   DETAIL_marketplace=""
STATUS_jira_cli="not-attempted";      DETAIL_jira_cli=""
STATUS_qmd_fork="not-attempted";      DETAIL_qmd_fork=""
STATUS_hermes="not-attempted";        DETAIL_hermes=""
STATUS_luna_template="not-attempted"; DETAIL_luna_template=""
STATUS_graphify="";                   DETAIL_graphify=""
STATUS_graph="";                      DETAIL_graph=""
STATUS_env_migration="";              DETAIL_env_migration=""
STATUS_cron_runner_migration="";      DETAIL_cron_runner_migration=""
STATUS_t3_providers="";               DETAIL_t3_providers=""
STATUS_agy_profiles="";               DETAIL_agy_profiles=""
STATUS_harness_links="";              DETAIL_harness_links=""
STATUS_tmp_reap="";                   DETAIL_tmp_reap=""
STATUS_config_ui="";                  DETAIL_config_ui=""
STATUS_statechart="";                 DETAIL_statechart=""
STATUS_luna_mcp="";                   DETAIL_luna_mcp=""
STATUS_codex_setup="";                DETAIL_codex_setup=""
STATUS_bypass_daemon="";              DETAIL_bypass_daemon="" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
STATUS_cgroup_watch="";               DETAIL_cgroup_watch=""
STATUS_telegram="";                  DETAIL_telegram=""
STATUS_afk_helper="";                DETAIL_afk_helper=""
PROBE_TOOL_ROWS=""

UPD_LEFT=""
upd_left() { UPD_LEFT="${UPD_LEFT:+$UPD_LEFT; }$1 ($2)"; }

_note_services() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user" unit found="" row status detail
    for unit in himmel-ui.service luna-mcp.service telegram-bridge.service himmel-bypass-launchd.service; do
        [ ! -e "$dir/$unit" ] || found="${found:+$found }$unit"
    done
    if [ -n "$found" ] && command -v systemctl >/dev/null 2>&1 && ! systemctl --user show-environment >/dev/null 2>&1; then
        upd_left "services $found" "no user service connection: systemctl --user does not answer"
    fi
    [ "$STATUS_codex_setup" != waiting ] || upd_left "Codex" "${DETAIL_codex_setup//$'\n'/ }"
    for row in "config_ui|$STATUS_config_ui|$DETAIL_config_ui" "luna_mcp|$STATUS_luna_mcp|$DETAIL_luna_mcp" \
        "telegram|$STATUS_telegram|$DETAIL_telegram" "bypass_daemon|$STATUS_bypass_daemon|$DETAIL_bypass_daemon"; do # t13b-ok: status names only, starts nothing
        IFS='|' read -r unit status detail <<< "$row"
        case "$status|$detail" in
            failed\|*|skipped\|"npm not on PATH"*) upd_left "$unit" "$detail" ;;
        esac
    done
}

UPD_SKIP=""
UPD_DRIFT_RAN=""
skipped() { case " $UPD_SKIP " in *" $1 "*) return 0 ;; esac; return 1; }
step() {
    local name="$1"
    shift
    skipped "$name" && return 0
    "$@"
}

_runtime_locked() {
    local entry body rc=0
    entry=$(GIT_NO_REPLACE_OBJECTS=1 git ls-tree --full-tree "$1" -- scripts/himmel/runtime.pointer) || return 2
    [ -n "$entry" ] || return 1
    body=$(GIT_NO_REPLACE_OBJECTS=1 git show "$1:scripts/himmel/runtime.pointer") || return 2
    grep -qx 'locked=1' <<<"$body" || rc=$?
    [ "$rc" -le 1 ] || return 2
    return "$rc"
}

_sync_locked_runtime() {
    local commit="$1" autostash="$2" rc=0 primary n="${GIT_CONFIG_COUNT:-0}"
    ! GIT_NO_REPLACE_OBJECTS=1 git merge-base --is-ancestor "$commit" HEAD 2>/dev/null || return 10
    _runtime_locked "$commit" || rc=$?
    case "$rc" in
        0) ;;
        1) return 10 ;;
        *) echo "update: cannot read the runtime pointer at $commit — HEAD was not moved." >&2; return 1 ;;
    esac
    primary=$(bash "$ROOT/scripts/himmel/station-record.sh" show | awk -F= '$1 == "primary" { print substr($0, 9); exit }') || primary=""
    if [ -z "$primary" ] || ! [ "$primary" -ef "$ROOT" ]; then
        echo "update: $commit pins a locked runtime and the station record does not name this checkout — HEAD was not moved. Run: bash \"$ROOT/scripts/himmel/station-record.sh\" set --primary \"$ROOT\" and then update again." >&2
        return 1
    fi
    if [ -n "$autostash" ]; then
        env "GIT_CONFIG_COUNT=$((n + 1))" "GIT_CONFIG_KEY_$n=merge.autostash" "GIT_CONFIG_VALUE_$n=true" \
            bash "$ROOT/scripts/himmel/sync-primary.sh" --rev "$commit" || return 1
    else
        bash "$ROOT/scripts/himmel/sync-primary.sh" --rev "$commit" || return 1
    fi
}

pull_floor_gate() {
    local floor_rc=0
    chain_floor_check claude "${HIMMEL_UPDATE_CLAUDE_BIN:-claude}" || floor_rc=$? # launch-profile-ok: version check, not a launch; launch-guard-ok: version check, not a launch
    case "$floor_rc" in
        1|2)
            echo "update: nothing was pulled. $(chain_floor_message claude)" >&2
            STATUS_pull="failed"; DETAIL_pull="Claude Code ${CHAIN_FLOOR_SEEN:-with an unreadable version} is below $CHAIN_MIN_CLAUDE"
            return 1 ;;
    esac
}

update_pull() {
    local before after autostash="" channel
    pull_floor_gate || return 1
    if ! channel=$(_resolve_update_channel); then
        STATUS_pull="failed"; DETAIL_pull="could not resolve update channel — see the message above"
        return 1
    fi
    if [ -n "$channel" ]; then
        _channel_follow "$channel" apply
        return $?
    fi
    before=$(git rev-parse HEAD 2>/dev/null || echo "")
    [ "${HIMMEL_UPDATE_AUTOSTASH:-}" = "1" ] && autostash="--autostash"
    local cur remote mref tip sync_rc=10 pull_rc=0
    cur=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || echo "")
    remote=$(git config "branch.$cur.remote" 2>/dev/null || echo "")
    mref=$(git config "branch.$cur.merge" 2>/dev/null || echo "")
    if [ -z "$remote" ] || [ -z "$mref" ] \
        || ! git fetch -q "$remote" "$mref" \
        || ! tip=$(git rev-parse --verify -q 'FETCH_HEAD^{commit}'); then
        pull_rc=1
    else
        sync_rc=0
        _sync_locked_runtime "$tip" "$autostash" || sync_rc=$?
        case "$sync_rc" in
            0) ;;
            10) git merge --ff-only ${autostash:+"$autostash"} "$tip" || pull_rc=1 ;;
            *) pull_rc=1 ;;
        esac
    fi
    if [ "$pull_rc" -ne 0 ]; then
        STATUS_pull="failed"
        if [ "$sync_rc" -eq 1 ]; then
            DETAIL_pull="update with a locked runtime failed — see the output above, then re-run"
        elif [ -n "$autostash" ]; then
            DETAIL_pull="pull failed with autostash active — any local changes are preserved in 'git stash list'; see the git output above, resolve manually, then re-run"
        else
            DETAIL_pull="pull was not a fast-forward (branch '$branch' diverged from upstream, or local edits block it) — resolve manually, then re-run"
        fi
        return 1
    fi
    if [ -n "$autostash" ] && [ -n "$(git ls-files --unmerged 2>/dev/null)" ]; then
        STATUS_pull="failed"
        DETAIL_pull="pull applied but autostash reapply conflicted — your local changes are preserved in 'git stash list' and left as conflict markers; resolve them (or 'git checkout -- .' then 'git stash pop' later), then re-run"
        return 1
    fi
    after=$(git rev-parse HEAD 2>/dev/null || echo "")
    if [ "$before" = "$after" ]; then
        STATUS_pull="up-to-date"; DETAIL_pull="already at ${after:-?}"
    else
        STATUS_pull="updated"; DETAIL_pull="${before:-?} -> ${after:-?}"
    fi
    return 0
}

_last_line_trimmed() {
    local line
    line=$(printf '%s' "$1" | tail -1)
    printf '%s' "${line#"${line%%[![:space:]]*}"}"
}

update_marketplace() {
    local mode="$1"
    local claude_bin="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
    if ! command -v "$claude_bin" >/dev/null 2>&1; then
        STATUS_marketplace="skipped"; DETAIL_marketplace="claude CLI not on PATH"
        [ ! -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" ] ||
            upd_left "Claude plugins" "claude CLI not on PATH"
        return 0
    fi
    if [ "$mode" = "check" ]; then
        STATUS_marketplace="skipped"; DETAIL_marketplace="check mode — re-sync deferred to apply"
        return 0
    fi
    local update_rc=0 rs_pre current=0
    rs_pre=$(_rs_source_stamp marketplace 2>/dev/null) || rs_pre=""
    if [ -n "$rs_pre" ] && [ -z "$(_rs_dirty marketplace)" ] && ! _rs_stale_marketplace; then
        current=1
    else
        "$claude_bin" plugin marketplace update himmel || update_rc=$?
    fi

    local cache="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/cache"
    local swept=0
    if [ -d "$cache" ]; then
        while IFS= read -r -d '' stale; do
            rm -rf "$stale" && swept=$((swept + 1))
        done < <(find "$cache" -maxdepth 1 -type d -name 'temp_git_*' -mmin +1440 -print0 2>/dev/null)  # gnu-ok: -maxdepth/-type/-mmin/-print0 are all supported by BSD find (macOS) too, not GNU-only
    fi
    local sweep_detail=""
    [ "$swept" -eq 0 ] || sweep_detail="; swept $swept stale temp_git_* dir(s) from plugin cache"

    local bump="$ROOT/scripts/codex/bump-codex-sessionend-timeout.sh"
    if [ -f "$bump" ]; then
        bash "$bump" >/dev/null 2>&1 || sweep_detail="$sweep_detail; codex SessionEnd bump skipped a file, run scripts/codex/bump-codex-sessionend-timeout.sh"
    fi

    if [ "$current" -eq 1 ]; then
        STATUS_marketplace="current"; DETAIL_marketplace="nothing moved since the last re-sync$sweep_detail"
        return 0
    fi
    if [ "$update_rc" -eq 0 ]; then
        _rs_stamp_built marketplace "$rs_pre"
        STATUS_marketplace="updated"; DETAIL_marketplace="re-synced from local dir$sweep_detail"
        return 0
    fi
    STATUS_marketplace="failed"
    DETAIL_marketplace="$claude_bin plugin marketplace update himmel failed — run it yourself$sweep_detail"
    return 1
}

update_jira_cli() {
    local mode="$1"
    local jira_dir="$ROOT/scripts/jira"

    if [ ! -f "$jira_dir/package.json" ]; then
        STATUS_jira_cli="skipped"; DETAIL_jira_cli="scripts/jira not found"
        return 0
    fi
    _ver_jira_row "$jira_dir"
    local pm=""
    if command -v npm >/dev/null 2>&1; then
        pm=npm
    elif command -v bun >/dev/null 2>&1; then
        pm=bun
    fi
    if [ -z "$pm" ]; then
        STATUS_jira_cli="skipped"; DETAIL_jira_cli="no npm or bun on PATH"
        return 0
    fi
    if [ "$mode" = "check" ]; then
        STATUS_jira_cli="skipped"; DETAIL_jira_cli="check mode — rebuild deferred to apply"
        return 0
    fi
    local rs_pre
    rs_pre=$(_rs_source_stamp jira_cli 2>/dev/null) || rs_pre=""
    if [ -n "$rs_pre" ] && [ -d "$jira_dir/node_modules" ] && [ -z "$(_rs_dirty jira_cli)" ] && ! _rs_stale_jira_cli; then
        STATUS_jira_cli="current"; DETAIL_jira_cli="built from this source"
        return 0
    fi
    if [ "$pm" = "npm" ]; then
        if ( cd "$jira_dir" && npm install --silent && npm run build --silent ); then
            _rs_stamp_built jira_cli "$rs_pre"
            STATUS_jira_cli="updated"; DETAIL_jira_cli="rebuilt via npm"
            return 0
        fi
    else
        if ( cd "$jira_dir" && bun install && bun run build ); then
            _rs_stamp_built jira_cli "$rs_pre"
            STATUS_jira_cli="updated"; DETAIL_jira_cli="rebuilt via bun"
            return 0
        fi
    fi
    STATUS_jira_cli="failed"
    DETAIL_jira_cli="build failed — (cd scripts/jira && $pm install && $pm run build)"
    return 1
}

update_statechart_renderer() {
    local mode="$1" site="$ROOT/site"
    if [ ! -f "$site/package-lock.json" ]; then
        STATUS_statechart="skipped"; DETAIL_statechart="site/package-lock.json not found"
        return 0
    fi
    # shellcheck source=lib/statechart-renderer.sh
    # shellcheck disable=SC1091
    . "$ROOT/scripts/lib/statechart-renderer.sh"
    if statechart_pele_state "$site"; then
        STATUS_statechart="current"; DETAIL_statechart="Pele $PELE_INSTALLED matches the pin in site/package.json"
        return 0
    fi
    local why="Pele not installed (pinned $PELE_PINNED)"
    [ "$PELE_STATE" = "mismatch" ] && why="Pele $PELE_INSTALLED installed but site/package.json pins $PELE_PINNED"
    if [ "$mode" = "check" ]; then
        STATUS_statechart="drift"; DETAIL_statechart="$why — apply runs npm ci --ignore-scripts --include=dev in site/"
        return 0
    fi
    if ! command -v npm >/dev/null 2>&1; then
        STATUS_statechart="skipped"; DETAIL_statechart="$why — no npm on PATH; install Node.js, the next update retries"
        return 0
    fi
    echo "==> statechart renderer (npm ci --ignore-scripts --include=dev in site/)"
    if npm --prefix "$site" ci --ignore-scripts --include=dev --silent && statechart_pele_state "$site"; then
        STATUS_statechart="updated"; DETAIL_statechart="Pele $PELE_INSTALLED installed in site/node_modules"
        return 0
    fi
    STATUS_statechart="failed"
    DETAIL_statechart="$why — npm ci failed; by hand: npm --prefix site ci --ignore-scripts --include=dev"
    return 1
}

config_ui_confirm_up() {
    local unit="$1" n="${HIMMEL_UI_CONFIRM_SECS:-5}" i=0 s port
    port=$(sed -n 's/.*--service --port \([0-9][0-9]*\).*/\1/p' "${HIMMELCTL_SYSTEMD_USER_UNIT_DIR:-$HOME/.config/systemd/user}/$unit" 2>/dev/null | head -n 1)
    while [ "$i" -lt "$n" ]; do
        sleep 1
        s=$(systemctl --user is-active "$unit" 2>/dev/null) || true
        if [ "$s" != "active" ]; then CUI_CONFIRM_WHY="is-active says '${s:-nothing}'"; return 1; fi
        i=$((i + 1))
    done
    CUI_CONFIRM_NOTE=""
    if [ -z "$port" ]; then CUI_CONFIRM_NOTE="; HTTP not checked, the unit file names no port"
    elif ! command -v curl >/dev/null 2>&1; then CUI_CONFIRM_NOTE="; HTTP not checked, curl is missing"
    elif ! curl -fsS -o /dev/null --max-time 3 --noproxy 127.0.0.1 "http://127.0.0.1:$port/agui/" 2>/dev/null; then
        CUI_CONFIRM_WHY="no HTTP answer on 127.0.0.1:$port"; return 1
    fi
    return 0
}
update_config_ui() {
    local mode="$1"
    local web="$ROOT/scripts/config-ui/agui-web" unit="himmel-ui.service"
    local from to changed="" bun log state pending="$HOME/.himmel/state/config-ui-rebuild-pending"
    local built="$HOME/.himmel/state/config-ui-built-tree" tree built_tree="" stale=""
    [ -f "$web/package.json" ] || return 0
    if [ "$mode" != "check" ] && [ "$(git -C "$ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null)" != "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ]; then
        STATUS_config_ui="skipped"; DETAIL_config_ui="run from a linked worktree — $unit serves the primary checkout, so nothing was rebuilt; run the update there"
        return 0
    fi
    tree=$(git -C "$ROOT" rev-parse HEAD:scripts/config-ui 2>/dev/null) || tree=""
    [ ! -f "$built" ] || built_tree=$(cat "$built")
    [ -z "$tree" ] || [ ! -d "$web/dist" ] || [ "$built_tree" = "$tree" ] || stale=1
    if [ "$mode" = "check" ]; then
        changed=$(git diff --name-only HEAD '@{u}' -- scripts/config-ui 2>/dev/null) || changed=""
        [ -n "$changed" ] || [ -f "$pending" ] || [ -n "$stale" ] || return 0
        STATUS_config_ui="skipped"; DETAIL_config_ui="check mode — would rebuild the config UI bundle and restart $unit if running"
        return 0
    fi
    from="${PULL_HEAD_BEFORE:-}"
    to=$(git rev-parse HEAD 2>/dev/null) || to=""
    if [ "$mode" = "force" ]; then
        changed="force"
    elif [ -n "$from" ] && [ -n "$to" ] && [ "$from" != "$to" ]; then
        changed=$(git diff --name-only "$from" "$to" -- scripts/config-ui 2>/dev/null) || changed=""
    fi
    [ -n "$changed" ] || [ -f "$pending" ] || [ -n "$stale" ] || return 0

    echo ""
    echo "==> config UI rebuild (scripts/config-ui/agui-web/dist)"
    bun=$(resolve_bun 2>/dev/null) || bun=""
    if [ -z "$bun" ]; then
        mkdir -p "${pending%/*}" 2>/dev/null && : > "$pending" 2>/dev/null || true
        STATUS_config_ui="failed"; DETAIL_config_ui="bun not on PATH — the config UI was not rebuilt; $unit (if running) still serves the old build; install bun, the next update retries"
        return 1
    fi
    if ! log=$( (cd "$web" && "$bun" install --frozen-lockfile && "$bun" run build) 2>&1 ); then
        printf '%s\n' "$log" | tail -20 | sed 's/^/    /'
        mkdir -p "${pending%/*}" 2>/dev/null && : > "$pending" 2>/dev/null || true
        STATUS_config_ui="failed"
        DETAIL_config_ui="build failed — $unit left running on the old build; the next update retries, or by hand: (cd scripts/config-ui/agui-web && bun install --frozen-lockfile && bun run build), then systemctl --user restart $unit"
        return 1
    fi
    if [ -n "$tree" ]; then mkdir -p "${built%/*}" 2>/dev/null && printf '%s\n' "$tree" > "$built" 2>/dev/null || true; fi
    state=""
    if command -v systemctl >/dev/null 2>&1; then
        state=$(systemctl --user is-active "$unit" 2>/dev/null) || true
        if [ -z "$state" ]; then
            mkdir -p "${pending%/*}" 2>/dev/null && : > "$pending" 2>/dev/null || true
            STATUS_config_ui="failed"
            DETAIL_config_ui="bundle rebuilt but systemctl --user gave no answer for $unit — the next update retries, or restart it by hand"
            return 1
        fi
    fi
    if [ "$state" = "active" ] || [ "$state" = "activating" ] || [ "$state" = "failed" ]; then
        systemctl --user reset-failed "$unit" >/dev/null 2>&1 || true  # swallow-ok: nothing to reset on a healthy unit
        if systemctl --user restart "$unit" >/dev/null 2>&1; then
            if config_ui_confirm_up "$unit"; then
                rm -f "$pending"
                STATUS_config_ui="updated"; DETAIL_config_ui="bundle rebuilt, $unit restarted${CUI_CONFIRM_NOTE:-}"
                return 0
            fi
            mkdir -p "${pending%/*}" 2>/dev/null && : > "$pending" 2>/dev/null || true
            STATUS_config_ui="failed"
            DETAIL_config_ui="bundle rebuilt and $unit restarted but it did not stay up ($CUI_CONFIRM_WHY) — see: journalctl --user -u $unit; the next update retries"
            return 1
        fi
        mkdir -p "${pending%/*}" 2>/dev/null && : > "$pending" 2>/dev/null || true
        STATUS_config_ui="failed"
        DETAIL_config_ui="bundle rebuilt but systemctl --user restart $unit failed — the next update retries, or restart it by hand"
        return 1
    fi
    rm -f "$pending"
    STATUS_config_ui="updated"; DETAIL_config_ui="bundle rebuilt; $unit not active, nothing restarted"
    return 0
}

update_luna_mcp() {
    local dir="$ROOT/marketplace/plugins/luna-mcp" unit="luna-mcp.service" from to changed="" log served
    [ -f "$dir/package.json" ] || return 0
    from="${PULL_HEAD_BEFORE:-}"
    to=$(git rev-parse HEAD 2>/dev/null) || to=""
    { [ -n "$from" ] && [ -n "$to" ] && [ "$from" != "$to" ]; } || return 0
    changed=$(git diff --name-only "$from" "$to" -- marketplace/plugins/luna-mcp/src marketplace/plugins/luna-mcp/package.json marketplace/plugins/luna-mcp/package-lock.json marketplace/plugins/luna-mcp/tsconfig.json marketplace/plugins/luna-mcp/.claude-plugin/plugin.json 2>/dev/null) || changed=""
    [ -n "$changed" ] || return 0
    echo ""
    echo "==> luna-mcp rebuild (marketplace/plugins/luna-mcp/dist)"
    served=$(cd "$HOME/.local/share/himmel/luna-mcp" 2>/dev/null && pwd -P) || served=""
    if [ "$served" != "$(cd "$dir" && pwd -P)" ]; then
        STATUS_luna_mcp="skipped"; DETAIL_luna_mcp="$unit runs ~/.local/share/himmel/luna-mcp (${served:-absent}), not this checkout — nothing rebuilt or restarted"
        return 0
    fi
    if ! command -v systemctl >/dev/null 2>&1; then
        STATUS_luna_mcp="skipped"; DETAIL_luna_mcp="systemctl not found — nothing rebuilt or restarted"
        return 0
    fi
    if ! systemctl --user cat "$unit" >/dev/null 2>&1; then
        STATUS_luna_mcp="skipped"; DETAIL_luna_mcp="$unit is not installed (or the user bus did not answer) — nothing rebuilt or restarted"
        return 0
    fi
    if ! command -v npm >/dev/null 2>&1; then
        STATUS_luna_mcp="skipped"; DETAIL_luna_mcp="npm not on PATH — $unit still runs the old build; by hand: (cd marketplace/plugins/luna-mcp && npm install && npm run build), then systemctl --user try-restart $unit"
        return 0
    fi
    if ! log=$( (cd "$dir" && npm install --silent && npm run build --silent) 2>&1 ); then
        printf '%s\n' "$log" | tail -20 | sed 's/^/    /'
        STATUS_luna_mcp="failed"; DETAIL_luna_mcp="build failed — $unit left running on the old build; by hand: (cd marketplace/plugins/luna-mcp && npm install && npm run build), then systemctl --user try-restart $unit"
        return 1
    fi
    if systemctl --user try-restart "$unit" >/dev/null 2>&1; then
        STATUS_luna_mcp="updated"; DETAIL_luna_mcp="rebuilt, $unit try-restarted (a stopped unit stays stopped)"
        return 0
    fi
    STATUS_luna_mcp="failed"; DETAIL_luna_mcp="rebuilt but systemctl --user try-restart $unit failed — restart it by hand"
    return 1
}

update_cgroup_watch() {
    local mode="$1" name unit dir="$ROOT/scripts/station-ops" files file at started changed state would="" restarted="" bad=""
    local units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user" gitdir common command_line delay="${HIMMEL_CGROUP_CONFIRM_SECS:-3}"
    command -v systemctl >/dev/null 2>&1 || return 0
    [ -f "$units/himmel-cgroup-warden.service" ] || [ -f "$units/himmel-cgroup-sampler.service" ] || return 0
    if ! gitdir=$(git -C "$ROOT" rev-parse --absolute-git-dir 2>/dev/null) ||
       ! common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) ||
       [ -z "$gitdir" ] || [ -z "$common" ]; then
        STATUS_cgroup_watch="failed"; DETAIL_cgroup_watch="cannot verify the primary checkout"
        return 1
    fi
    [ "$gitdir" = "$common" ] || return 0
    for name in warden sampler; do
        unit="himmel-cgroup-$name.service"; files="cgroup-sampler.ts ../himmelctl/lib/cgroup.js ../config-ui/station-pressure.ts ../config-ui/token-file.ts"
        [ "$name" != warden ] || files="cgroup-warden.ts ../config-ui/agui/fleet.ts $files"
        grep -Fxq "ExecStart=/usr/bin/env bun $dir/cgroup-$name.ts" "$units/$unit" 2>/dev/null || continue
        state=$(systemctl --user is-active "$unit" 2>/dev/null) || true
        case "$state" in
            inactive|deactivating|unknown) continue ;;
            active|failed|activating) ;;
            *) bad="$bad $unit (cannot read service state)"; continue ;;
        esac
        command_line=$(systemctl --user show "$unit" -p ExecStart --value 2>/dev/null) || command_line=""
        case "$command_line" in
            "") bad="$bad $unit (cannot read service command)"; continue ;;
            *"argv[]=/usr/bin/env bun $dir/cgroup-$name.ts ;"*) ;;
            *) continue ;;
        esac
        if [ "$state" != active ]; then bad="$bad $unit (not active: $state)"; continue; fi
        started=$(busctl --user get-property org.freedesktop.systemd1 \
            "/org/freedesktop/systemd1/unit/himmel_2dcgroup_2d${name}_2eservice" \
            org.freedesktop.systemd1.Service ExecMainStartTimestamp 2>/dev/null) || started=""
        started=${started#t }
        case "$started" in ''|0|*[!0-9]*) bad="$bad $unit (start time not read)"; continue ;; esac
        changed=0
        for file in $files; do
            at=$(date -r "$dir/$file" +%s%6N 2>/dev/null) || { bad="$bad $unit ($file time not read)"; continue 2; }
            [ "$at" -le "$changed" ] || changed=$at
        done
        [ "$changed" -gt "$started" ] || continue
        if [ "$mode" = "check" ]; then would="$would $unit"; continue; fi
        case "$delay" in *[!0-9]*) bad="$bad $unit (invalid confirmation delay)"; continue ;; esac
        if ! systemctl --user try-restart "$unit" >/dev/null 2>&1; then
            bad="$bad $unit (restart refused)"; continue
        fi
        sleep "$delay" || { bad="$bad $unit (confirmation interrupted)"; continue; }
        state=$(systemctl --user is-active "$unit" 2>/dev/null) || state=""
        if [ "$state" = "active" ]; then restarted="$restarted $unit"; else bad="$bad $unit (not active after the restart)"; fi
    done
    [ -n "$would$restarted$bad" ] || return 0
    echo ""; echo "==> memory watcher"
    if [ -n "$bad" ]; then
        STATUS_cgroup_watch="failed"; DETAIL_cgroup_watch="${bad# } — see: journalctl --user -u <unit>${restarted:+; restarted:$restarted}${would:+; would restart:$would}"
        echo "    failed: $DETAIL_cgroup_watch"
        return 1
    fi
    if [ -n "$would" ]; then
        STATUS_cgroup_watch="skipped"; DETAIL_cgroup_watch="check mode — would restart${would} (its code changed)"
    else
        STATUS_cgroup_watch="updated"; DETAIL_cgroup_watch="its code changed; restarted$restarted"
    fi
    echo "    $DETAIL_cgroup_watch"
    return 0
}

update_bypass_daemon() { # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    local mode="$1" svc="$ROOT/scripts/station-ops/bypass-service.sh" out rc line arg=()
    [ -f "$svc" ] || return 0
    if [ "$mode" != "check" ] && [ "$(git -C "$ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null)" != "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ]; then
        return 0
    fi
    [ "$mode" != "check" ] || arg=(--check)
    out=$(bash "$svc" restart-if-changed ${arg[@]+"${arg[@]}"} 2>&1); rc=$?
    line=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | head -n 1)
    [ "$rc" -ne 0 ] || case "$line" in
        current*) return 0 ;;
        restarted*)
            echo ""; echo "==> bypass launch daemon"; echo "    $line" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
            STATUS_bypass_daemon="updated"; DETAIL_bypass_daemon="its script changed; the unit was restarted through the service manager" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
            return 0 ;;
        "would restart"*)
            STATUS_bypass_daemon="skipped"; DETAIL_bypass_daemon="check mode — would restart the bypass daemon unit (its script changed)" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
            return 0 ;;
        not-enabled:*|inactive:*|deferred:*)
            if [ "$mode" != "force" ] && [ ! -f "$HOME/.himmel/state/bypass-service/config" ]; then return 0; fi
            echo ""; echo "==> bypass launch daemon"; echo "    $line" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
            STATUS_bypass_daemon="skipped"; DETAIL_bypass_daemon="${line#*: }" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
            return 0 ;;
    esac
    echo ""; echo "==> bypass launch daemon"; echo "    ${line:-no answer from bypass-service.sh}" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    STATUS_bypass_daemon="failed"; DETAIL_bypass_daemon="${line#failed: }" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    [ -n "$line" ] || DETAIL_bypass_daemon="bypass-service.sh restart-if-changed gave no answer (rc $rc)" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    return 1
}

update_qmd_fork() {
    local mode="$1"
    local lib="$ROOT/scripts/lib/qmd-bin.sh"

    if [ ! -f "$lib" ]; then
        STATUS_qmd_fork="skipped"; DETAIL_qmd_fork="qmd-bin.sh not found"
        return 0
    fi
    if ! command -v git >/dev/null 2>&1 || ! command -v bun >/dev/null 2>&1; then
        STATUS_qmd_fork="skipped"; DETAIL_qmd_fork="git or bun not on PATH"
        QMD_FORK_BUN_MISSING=1
        QMD_FORK_MISSING_TOOLS=""
        command -v git >/dev/null 2>&1 || QMD_FORK_MISSING_TOOLS="git"
        command -v bun >/dev/null 2>&1 || QMD_FORK_MISSING_TOOLS="${QMD_FORK_MISSING_TOOLS:+$QMD_FORK_MISSING_TOOLS, }bun"
        return 0
    fi
    # shellcheck source=lib/qmd-bin.sh
    # shellcheck disable=SC1090,SC1091
    if ! . "$lib"; then
        STATUS_qmd_fork="failed"; DETAIL_qmd_fork="could not source qmd-bin.sh"
        _ver_row qmd_fork - - unknown "could not source qmd-bin.sh"
        return 1
    fi
    if qmd_fork_served; then
        STATUS_qmd_fork="up-to-date"; DETAIL_qmd_fork="$(qmd_cmd --version 2>/dev/null)"
        _ver_row qmd_fork "$(_ver_qmd_installed)" "pin $(_qmd_fork_ref | cut -c1-7)" current
        return 0
    fi
    if [ "$mode" = "check" ]; then
        STATUS_qmd_fork="skipped"; DETAIL_qmd_fork="update available — run without --check to install"
        _ver_row qmd_fork "$(_ver_qmd_installed)" "pin $(_qmd_fork_ref | cut -c1-7)" behind "fork build not served at the pin"
        return 0
    fi
    if qmd_install; then
        STATUS_qmd_fork="updated"; DETAIL_qmd_fork="$(qmd_cmd --version 2>/dev/null)"
        if qmd_daemon_serving; then
            DETAIL_qmd_fork="${DETAIL_qmd_fork:+$DETAIL_qmd_fork }(daemon restart pending)"
            QMD_DAEMON_RESTART_PENDING=1
            QMD_FORK_BUILD_STAMP="$(_qmd_build_stamp)"
        fi
        return 0
    fi
    STATUS_qmd_fork="failed"
    DETAIL_qmd_fork="qmd_install failed — see: bash scripts/lib/qmd-bin.sh install"
    return 1
}

qmd_daemon_serving() {
    local url body tok hostport hdrs="$ROOT/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh"
    local payload='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"himmel-update","version":"1"}}}'
    url="${QMD_MCP_URL:-http://localhost:8181/mcp}"
    command -v curl >/dev/null 2>&1 || return 1
    tok="$(bash "$hdrs" --token-for "$url" 2>/dev/null)"
    if [ -n "$tok" ]; then
        body="$(printf 'header = "Authorization: Bearer %s"\n' "$tok" | curl -q -s -m 2 --noproxy '*' -g -K - -X POST \
            -H 'Content-Type: application/json' \
            -H 'Accept: application/json, text/event-stream' \
            -d "$payload" "$url" 2>/dev/null)" || return 1
    else
        body="$(curl -s -m 2 -X POST \
            -H 'Content-Type: application/json' \
            -H 'Accept: application/json, text/event-stream' \
            -d "$payload" "$url" 2>/dev/null)" || return 1
    fi
    if printf '%s' "$body" | grep -Eq '"serverInfo"[[:space:]]*:[[:space:]]*\{[^}]*"name"[[:space:]]*:[[:space:]]*"qmd"'; then
        return 0
    fi
    hostport="${url#*://}"; hostport="${hostport%%/*}"
    [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' -X POST \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        -d "$payload" "$url" 2>/dev/null)" = 401 ] || return 1
    case "$(curl -s -m 2 "${url%%://*}://$hostport/health" 2>/dev/null)" in
        *'"status":"ok"'*'"uptime":'*) return 0 ;;
        *) return 1 ;;
    esac
}

report_qmd_daemon_restart() {
    [ "${QMD_DAEMON_RESTART_PENDING:-0}" = "1" ] || return 0
    local ensure="$ROOT/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" rc=0  # t13b-ok: path of the existing repo script, starts nothing
    if [ -f "$ensure" ] && [ -n "${QMD_FORK_BUILD_STAMP:-}" ]; then
        echo ""
        echo "==> qmd daemon: restarting it onto the new build"  # t13b-ok: progress text only, starts nothing
        bash "$ensure" --recycle-if-stale "$QMD_FORK_BUILD_STAMP" || rc=$?
        if [ "$rc" -eq 10 ]; then
            echo "    qmd daemon restart skipped: qmd is turned off (QMD_DAEMON_DISABLED or the operator-off marker)."  # t13b-ok: progress text only, starts nothing
            return 0
        fi
        if [ "$rc" -eq 0 ]; then
            QMD_DAEMON_RESTART_PENDING=0 # t13b-ok: clears the notice flag, starts nothing
            echo "    qmd daemon restarted: the new build is serving."  # t13b-ok: progress text only, starts nothing
            return 0
        fi
        echo "    automatic restart failed (rc $rc) — the manual steps follow."
    fi
    echo ""
    echo "==> qmd daemon restart REQUIRED"
    echo "    A new qmd build was installed, but the daemon on ${QMD_MCP_URL:-http://localhost:8181/mcp}"
    echo "    may still be serving the OLD code from memory, or may be down if an"
    echo "    automatic restart stopped it. Stopping it is process termination,"
    echo "    which an agent may not do — run this yourself (skip step 2 when step 1"
    echo "    lists nothing):"
    echo ""
    echo "      # 1. LOOK — confirm these are the daemon, and only the daemon:"
    echo "      ps -axww -o pid=,command= | grep '[q]md.*mcp.*--http'"
    echo "      # 2. STOP — same filter, once the list above looks right:"
    echo "      pkill -f 'qmd.*mcp.*--http'"
    echo "      # 3. RESTART:"
    echo "      bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" # t13b-ok: printed restart hint naming the existing script
}

HOOK_PIN_PATHS="scripts/hooks scripts/guardrails scripts/lib scripts/handover marketplace/plugins/himmel-ops/hooks marketplace/plugins/himmel-bus/lib"
report_session_restart_required() {
    [ -n "${CLAUDECODE:-}" ] || return 0
    [ -n "${PULL_HEAD_BEFORE:-}" ] || return 0
    local after changed
    after=$(git rev-parse HEAD 2>/dev/null) || return 0
    [ "$PULL_HEAD_BEFORE" != "$after" ] || return 0
    local default_name anchor
    default_name=$(default_branch "$ROOT" 2>/dev/null) || default_name=''
    anchor=''
    [ -z "$default_name" ] || anchor=$(git rev-parse --verify --quiet "refs/remotes/origin/$default_name" 2>/dev/null) || anchor=''
    [ -z "$anchor" ] || [ "$after" != "$anchor" ] || return 0
    # shellcheck disable=SC2086  # fixed literal path list, split intentionally
    changed=$(git diff --name-only "$PULL_HEAD_BEFORE" "$after" -- $HOOK_PIN_PATHS 2>/dev/null) || return 0
    changed=$(printf '%s\n' "$changed" | grep -E '\.sh$|^marketplace/plugins/himmel-bus/lib/[^/]+\.mjs$') || changed=''
    [ -n "$changed" ] || return 0
    echo ""
    echo "==> RESTART CLAUDE NOW — this session can no longer run Bash or Edit (#2591)"
    echo "    The pull changed hook-pinned files (e.g. ${changed%%$'\n'*})."
    echo "    hook-integrity now DENIES every Bash and Edit call in this Claude session"
    echo "    (re-pin refused: not the anchor tip). Exit claude and start a new session."
}

update_afk_helper() {
    local mode="${1:-check}" lib="$ROOT/scripts/lib/afk-sudo" stale n me cmd
    [ -r "$lib/install.sh" ] || return 0
    # shellcheck source=lib/afk-sudo/install.sh
    stale=$( ( . "$lib/install.sh" && stale_files "$lib" "${HIMMEL_AFK_LIBEXEC:-/usr/local/libexec/himmel}" ) 2>/dev/null) || return 0
    [ -n "$stale" ] || return 0
    n=$(printf '%s\n' "$stale" | wc -l | tr -d ' ')
    me=$(id -un)
    cmd=$(printf 'sudo bash %q --user %q' "$lib/install.sh" "$me")
    echo ""
    echo "==> afk-sudo root helper is OLDER than this checkout"
    echo "    $n installed file(s) differ, e.g. ${stale%%$'\n'*}; a pull never refreshes the root-owned copies."
    if [ "$mode" = "apply" ] && [ "$UPD_NO_SUDO" != 1 ] && upd_interactive && command -v sudo >/dev/null 2>&1; then
        echo "    refreshing with sudo — you may be asked for your password."
        if sudo bash "$lib/install.sh" --user "$me"; then
            echo "    refreshed: the installed afk-sudo helper now matches this checkout."
            STATUS_afk_helper="updated"; DETAIL_afk_helper="$n root-owned file(s) refreshed with sudo"
        else
            echo "    WARNING: the sudo refresh failed — run it again by hand: $cmd"
            STATUS_afk_helper="failed"; DETAIL_afk_helper="sudo refresh failed; run: $cmd"
        fi
        return 0
    fi
    echo "    WARNING: not refreshed (needs sudo at an interactive terminal; skipped under --check, --no-sudo or a non-TTY run)."
    echo "    Refresh them (operator, at a terminal): $cmd"
    STATUS_afk_helper="skipped"; DETAIL_afk_helper="stale; run: $cmd"
    return 0
}

update_telegram_bridge() {
    local mode="${1:-apply}" unit="telegram-bridge.service" reason="" from to changed="" state n="${HIMMEL_TELEGRAM_CONFIRM_SECS:-3}"
    if [ "$mode" = "apply" ] && [ "$(git -C "$ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null)" != "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ]; then
        return 0
    fi
    from="${PULL_HEAD_BEFORE:-}"
    to=$(git rev-parse HEAD 2>/dev/null) || to=""
    if [ "$mode" = "force" ]; then
        changed="force"
    elif [ "$mode" = "check" ]; then
        changed=$(git diff --name-only HEAD '@{u}' -- scripts/telegram marketplace/plugins/telegram-himmel 2>/dev/null) || changed=""
    elif [ -n "$from" ] && [ -n "$to" ] && [ "$from" != "$to" ]; then
        changed=$(git diff --name-only "$from" "$to" -- scripts/telegram marketplace/plugins/telegram-himmel 2>/dev/null) || changed=""
    fi
    [ -n "$changed" ] || return 0
    if ! command -v systemctl >/dev/null 2>&1; then
        reason="systemctl not found"
    elif ! systemctl --user cat "$unit" >/dev/null 2>&1; then
        reason="$unit is not installed (or the user bus did not answer)"
    fi
    if [ -n "$reason" ]; then
        STATUS_telegram="skipped"; DETAIL_telegram="$reason — nothing restarted"
        return 0
    fi
    if [ "$mode" = "check" ]; then
        STATUS_telegram="skipped"; DETAIL_telegram="check mode — would restart $unit (telegram files changed upstream)"
        return 0
    fi
    echo ""
    echo "==> telegram bridge restart ($unit)"
    state=$(systemctl --user is-active "$unit" 2>/dev/null) || true
    case "$state" in
        active|activating) ;;
        *)
            echo "    $unit is not running (${state:-no answer}) — left as it is."
            STATUS_telegram="skipped"; DETAIL_telegram="$unit not active (${state:-no answer}) — nothing restarted"
            return 0 ;;
    esac
    if ! systemctl --user restart "$unit" >/dev/null 2>&1; then
        echo "    ERROR: systemctl --user restart $unit failed."
        STATUS_telegram="failed"; DETAIL_telegram="systemctl --user restart $unit failed — restart it by hand"
        return 1
    fi
    [ "$n" -le 0 ] || sleep "$n"
    state=$(systemctl --user is-active "$unit" 2>/dev/null) || true
    if [ "$state" != "active" ]; then
        echo "    ERROR: $unit restarted but is '${state:-no answer}', not active — see: journalctl --user -u $unit"
        STATUS_telegram="failed"; DETAIL_telegram="restarted but did not stay active (${state:-no answer}) — see: journalctl --user -u $unit"
        return 1
    fi
    echo "    restarted; $unit is active."
    STATUS_telegram="updated"; DETAIL_telegram="$unit restarted and active"
    return 0
}

_bun_has_apt() { command -v apt-get >/dev/null 2>&1; }

_bun_install_hint() {
    local pin="$1"
    if _bun_has_apt; then
        echo "bash scripts/machine-setup/ubuntu.sh   (installs the checksum-pinned bun${pin:+ $pin})"
    elif [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then
        echo "brew install oven-sh/bun/bun   (brew's current bun, which can be newer than the pin)"
    else
        echo "install bun ${pin:-at the .bun-version pin} with your package manager (docs/setup/new-machine.md)"
    fi
}

report_qmd_bun_missing() {
    [ "${QMD_FORK_BUN_MISSING:-0}" = "1" ] || return 0
    echo ""
    echo "==> qmd fork update DISABLED"
    echo "    WARNING: ${QMD_FORK_MISSING_TOOLS:-git or bun} not on PATH — qmd will NEVER update"
    echo "    on this machine until that is fixed. The status table below reports this as"
    echo "    'skipped', which looks like routine no-op — it is not."
    case "${QMD_FORK_MISSING_TOOLS:-}" in
        *bun*) echo "    Install bun: $(_bun_install_hint "")   (see docs/setup/new-machine.md)" ;;
    esac
    case "${QMD_FORK_MISSING_TOOLS:-}" in
        *git*) echo "    Install git via your OS package manager (see docs/setup/new-machine.md)" ;;
    esac
    return 0
}

run_hermes_step() {
    local mode="$1"
    local out rc
    if out=$(update_hermes "$mode" 2>&1); then rc=0; else rc=$?; fi
    printf '%s\n' "$out"
    DETAIL_hermes="$(_last_line_trimmed "$out")"
    if [ "$mode" = "check" ]; then
        STATUS_hermes="skipped"
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        STATUS_hermes="failed"
        return 1
    fi
    case "$out" in
        *"skip:"*) STATUS_hermes="skipped" ;;
        *)         STATUS_hermes="updated" ;;
    esac
    return 0
}

update_luna_template() {
    local mode="$1"
    load_dotenv LUNA_VAULT_PATH 2>/dev/null || true
    local vault="${LUNA_VAULT_PATH:-}" vsrc=""
    if [ -z "$vault" ] && command -v jq >/dev/null 2>&1; then
        local prof sett optout=""
        prof=$(_channel_profile_path)
        if [ -f "$prof" ]; then
            vault=$(jq -r 'if (.vault.mode // "none") != "none" then (.vault.path // "") else "" end' "$prof" 2>/dev/null) || vault=""
            [ -n "$vault" ] && vsrc="install profile"
            [ "$(jq -r '.vault.mode // ""' "$prof" 2>/dev/null)" = "none" ] && optout=1
        fi
        if [ -z "$vault" ] && [ -z "$optout" ]; then
            sett="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
            if [ -f "$sett" ]; then
                vault=$(jq -r '.env.LUNA_VAULT_PATH // ""' "$sett" 2>/dev/null) || vault=""
                [ -n "$vault" ] && vsrc="Claude settings"
            fi
        fi
    fi
    local template="$ROOT/templates/luna-second-brain"
    local upgrade="$template/scripts/upgrade.sh"

    local note=""; [ -n "$vsrc" ] && note=" (vault from $vsrc)"
    if [ -z "$vault" ]; then
        STATUS_luna_template="skipped"; DETAIL_luna_template="LUNA_VAULT_PATH not set"
        return 0
    fi
    if [ ! -d "$vault" ]; then
        STATUS_luna_template="skipped"; DETAIL_luna_template="LUNA_VAULT_PATH is set but is not a directory$note"
        return 0
    fi
    if [ ! -f "$upgrade" ]; then
        STATUS_luna_template="skipped"; DETAIL_luna_template="upgrade.sh not found ($upgrade)"
        return 0
    fi

    local pc_note=""
    if ! command -v pre-commit >/dev/null 2>&1; then
        local pc_fix
        if command -v uv >/dev/null 2>&1; then pc_fix="uv tool install pre-commit"
        elif command -v pipx >/dev/null 2>&1; then pc_fix="pipx install pre-commit"
        elif [ "$(uname -s)" = "Darwin" ]; then pc_fix="brew install uv, then uv tool install pre-commit"
        else pc_fix="bash scripts/machine-setup/ubuntu.sh (installs the checksum-pinned uv), then uv tool install pre-commit"
        fi
        echo "    FIX: pre-commit is not on PATH — the vault's git hooks (the secret scan) need it, so the upgrade fails closed. Install: $pc_fix"
        pc_note=" — pre-commit is not on PATH (install: $pc_fix)"
    fi

    local flag="--check"
    [ "$mode" = "apply" ] && flag="--yes"
    local out rc
    if out=$(bash "$upgrade" --template-dir "$template" --vault-dir "$vault" "$flag" 2>&1); then rc=0; else rc=$?; fi
    printf '%s\n' "$out"
    if [ "$mode" = "check" ]; then
        STATUS_luna_template="skipped"; DETAIL_luna_template="$(_last_line_trimmed "$out")$note"
        _ver_luna_row "$out" "$rc"
        return 0
    fi
    if [ "$rc" -eq 0 ]; then
        if printf '%s' "$out" | grep -qi "already current"; then
            STATUS_luna_template="up-to-date"
        else
            STATUS_luna_template="updated"
        fi
        DETAIL_luna_template="$(_last_line_trimmed "$out")$note"
        return 0
    fi
    if [ "$rc" -eq 3 ]; then
        STATUS_luna_template="needs-reconcile"; DETAIL_luna_template="$(_last_line_trimmed "$out")$note"
        local held keeps="" rel
        held=$(printf '%s\n' "$out" | sed -n -e 's/^ *local edits withheld (not overwritten): \(.*\) (backup:.*/\1/p' -e t -e 's/^ *local edits withheld (not overwritten): \(.*\)$/\1/p')
        while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            keeps="$keeps --keep $(printf %q "$rel")"
        done <<EOF
$held
EOF
        if [ -n "$keeps" ]; then
            echo "    reconcile: keep your edit(s) as below, or take the template's copy with --take <rel> (--take-template for all):"
            printf '        bash %q --template-dir %q --vault-dir %q%s --yes\n' "$upgrade" "$template" "$vault" "$keeps"
        fi
        return 0
    fi
    STATUS_luna_template="failed"
    if [ -f "$vault/_CLAUDE.md.template-merge" ]; then DETAIL_luna_template="upgrade.sh exited $rc$pc_note — see docs/luna, resolve any _CLAUDE.md.template-merge conflict"; else DETAIL_luna_template="upgrade.sh exited $rc$pc_note — ${out%%$'\n'*}"; fi
    return 1
}

print_status_table() {
    echo ""
    echo "==> update chain status"
    local id status detail
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        case "$id" in
            pull)          status="$STATUS_pull";          detail="$DETAIL_pull" ;;
            marketplace)   status="$STATUS_marketplace";   detail="$DETAIL_marketplace" ;;
            jira_cli)      status="$STATUS_jira_cli";      detail="$DETAIL_jira_cli" ;;
            qmd_fork)      status="$STATUS_qmd_fork";      detail="$DETAIL_qmd_fork" ;;
            hermes)        status="$STATUS_hermes";        detail="$DETAIL_hermes" ;;
            luna_template) status="$STATUS_luna_template"; detail="$DETAIL_luna_template" ;;
        esac
        if skipped "$id" && [ "$status" != failed ]; then status="left out"; detail="asked for with --skip"; fi
        printf '    %-14s %-14s %s\n' "$id" "$status" "$detail"
    done <<EOF
pull
marketplace
jira_cli
qmd_fork
hermes
luna_template
EOF
    local left why
    for left in $UPD_SKIP; do
        case "$left" in
            pull|marketplace|jira_cli|qmd_fork|hermes|luna_template) continue ;;
            plugins) why="report left out with --skip; plugins are still installed and updated" ;;
            plugin-refresh) why="refresh left out with --skip; installed plugins are still updated" ;;
            drift-check)
                why="asked for with --skip"
                [ -z "$UPD_DRIFT_RAN" ] || why="read-only pass of --check left out with --skip; the drift repair still ran" ;;
            *) why="asked for with --skip" ;;
        esac
        printf '    %-14s %-14s %s\n' "$left" "left out" "$why"
    done
    if [ -n "$STATUS_graphify" ]; then
        printf '    %-14s %-14s %s\n' "graphify" "$STATUS_graphify" "$DETAIL_graphify"
    fi
    if [ -n "$STATUS_graph" ]; then
        printf '    %-14s %-14s %s\n' "graph" "$STATUS_graph" "$DETAIL_graph"
    fi
    if [ -n "$STATUS_env_migration" ]; then
        printf '    %-14s %-14s %s\n' "env_migration" "$STATUS_env_migration" "$DETAIL_env_migration"
    fi
    if [ -n "$STATUS_cron_runner_migration" ]; then
        printf '    %-14s %-14s %s\n' "cron_runner" "$STATUS_cron_runner_migration" "$DETAIL_cron_runner_migration"
    fi
    if [ -n "$STATUS_config_ui" ]; then
        printf '    %-14s %-14s %s\n' "config_ui" "$STATUS_config_ui" "$DETAIL_config_ui"
    fi
    if [ -n "$STATUS_statechart" ]; then
        printf '    %-14s %-14s %s\n' "statechart" "$STATUS_statechart" "$DETAIL_statechart"
    fi
    if [ -n "$STATUS_codex_setup" ]; then
        printf '    %-14s %-14s %s\n' "codex_setup" "$STATUS_codex_setup" "$DETAIL_codex_setup"
    fi
    if [ -n "$STATUS_luna_mcp" ]; then
        printf '    %-14s %-14s %s\n' "luna_mcp" "$STATUS_luna_mcp" "$DETAIL_luna_mcp"
    fi
    if [ -n "$STATUS_bypass_daemon" ]; then # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
        printf '    %-14s %-14s %s\n' "bypass_daemon" "$STATUS_bypass_daemon" "$DETAIL_bypass_daemon" # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    fi
    if [ -n "$STATUS_cgroup_watch" ]; then
        printf '    %-14s %-14s %s\n' "cgroup_watch" "$STATUS_cgroup_watch" "$DETAIL_cgroup_watch"
    fi
    if [ -n "$STATUS_telegram" ]; then
        printf '    %-14s %-14s %s\n' "telegram" "$STATUS_telegram" "$DETAIL_telegram"
    fi
    if [ -n "$STATUS_afk_helper" ]; then
        printf '    %-14s %-14s %s\n' "afk_helper" "$STATUS_afk_helper" "$DETAIL_afk_helper"
    fi
    if [ -n "$STATUS_agy_profiles" ]; then
        printf '    %-14s %-14s %s\n' "agy_profiles" "$STATUS_agy_profiles" "$DETAIL_agy_profiles"
    fi
    if [ -n "$STATUS_t3_providers" ]; then
        printf '    %-14s %-14s %s\n' "t3_providers" "$STATUS_t3_providers" "$DETAIL_t3_providers"
    fi
    if [ -n "$STATUS_harness_links" ]; then
        printf '    %-14s %-14s %s\n' "harness_links" "$STATUS_harness_links" "$DETAIL_harness_links"
    fi
    if [ -n "$STATUS_tmp_reap" ]; then
        printf '    %-14s %-14s %s\n' "tmp_reap" "$STATUS_tmp_reap" "$DETAIL_tmp_reap"
    fi
    local pt_name pt_status pt_detail
    while IFS='|' read -r pt_name pt_status pt_detail; do
        [ -n "$pt_name" ] || continue
        printf '    %-14s %-14s %s\n' "$pt_name" "$pt_status" "$pt_detail"
    done <<EOF
$PROBE_TOOL_ROWS
EOF
}

_ver_row() {
    [ -n "${VER_FILE:-}" ] || return 0
    local note="${5:-}"
    printf '%s|%s|%s|%s|%s\n' "$1" "${2//|//}" "${3//|//}" "$4" "${note//|//}" >> "$VER_FILE"
}

_ver_describe() {
    local ref="${1:-HEAD}" d s
    d=$(git describe --tags --always "$ref" 2>/dev/null) || d="?"
    s=$(git rev-parse --short "$ref" 2>/dev/null) || s="?"
    case "$d" in
        "$s"*|"?") printf '%s' "$d" ;;
        *)         printf '%s (%s)' "$d" "$s" ;;
    esac
}

_ver_qmd_installed() {
    local v
    v=$(qmd_cmd --version 2>/dev/null | head -1) || v=""
    printf '%s' "${v:-?}"
}

_ver_jira_row() {
    local dir="$1" dist="$1/dist/index.js" newer built
    if [ ! -f "$dist" ]; then
        _ver_row jira_cli "not built" "source" behind "scripts/jira/dist/index.js missing"
        return 0
    fi
    built=$(date -r "$dist" +%Y-%m-%d 2>/dev/null || echo "?")
    newer=$(find "$dir/src" "$dir/package.json" -type f -newer "$dist" 2>/dev/null | head -1 || true)
    if [ -n "$newer" ]; then
        _ver_row jira_cli "built $built" "source $(date -r "$newer" +%Y-%m-%d 2>/dev/null || echo "?")" behind "${newer#"$dir"/} is newer than the dist build"
    else
        _ver_row jira_cli "built $built" "source <= build" current
    fi
}

_ver_luna_row() {
    local out="$1" rc="$2" tmpl vault
    tmpl=$(printf '%s\n' "$out" | sed -n 's/.*template v\([0-9][^ ]*\) available (vault is v\([0-9][^)]*\)).*/\1/p' | head -1)
    vault=$(printf '%s\n' "$out" | sed -n 's/.*template v\([0-9][^ ]*\) available (vault is v\([0-9][^)]*\)).*/\2/p' | head -1)
    if [ -n "$tmpl" ] && [ -n "$vault" ]; then
        _ver_row luna_template "v$vault" "v$tmpl" behind
        return 0
    fi
    vault=$(printf '%s\n' "$out" | sed -n 's/.*vault is current (v\([0-9][^)]*\)).*/\1/p' | head -1)
    if [ -n "$vault" ] && [ "$rc" -eq 0 ]; then
        _ver_row luna_template "v$vault" "v$vault" current
        return 0
    fi
    _ver_row luna_template - - unknown "upgrade.sh --check gave no version (rc $rc)"
}

_ver_pm_rows() {
    local v pin=""
    if command -v npm >/dev/null 2>&1; then
        v=$(npm --version 2>/dev/null | head -1) || v=""
        _ver_row npm "${v:-?}" - info "ships with node; moves with the pinned node"
    else
        _ver_row npm - - n/a "not on PATH"
    fi
    [ -f "$ROOT/.bun-version" ] && pin="$(tr -d '[:space:]' < "$ROOT/.bun-version")"
    if ! command -v bun >/dev/null 2>&1; then
        _ver_row bun - "${pin:+.bun-version $pin}" n/a "not on PATH"
        return 0
    fi
    v=$(bun --version 2>/dev/null | head -1) || v=""
    if [ -z "$pin" ]; then
        _ver_row bun "${v:-?}" - info "no .bun-version pin"
        return 0
    fi
    case "$(_node_vs_pin "$v" "$pin")" in
        behind)  _ver_row bun "$v" ".bun-version $pin" behind ;;
        ahead)   _ver_row bun "$v" ".bun-version $pin" current "newer than the pin" ;;
        match)   _ver_row bun "$v" ".bun-version $pin" current ;;
        *)       _ver_row bun "${v:-?}" ".bun-version $pin" unknown "cannot compare these versions" ;;
    esac
}

_ver_nongit_row() {
    local inst rc=0
    # shellcheck source=lib/release-check.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$ROOT/scripts/lib/release-check.sh" ] && . "$ROOT/scripts/lib/release-check.sh"; } 2>/dev/null; then
        _ver_row himmel - - unknown "scripts/lib/release-check.sh missing or unreadable (broken install)"
        return 0
    fi
    if ! inst=$(release_installed_version "$ROOT"); then
        _ver_row himmel - - unknown "no readable VERSION file"
        return 0
    fi
    release_fetch_latest || rc=$?
    case "$rc" in
        0)
            if release_is_older "$inst" "$RELEASE_LATEST_TAG"; then
                _ver_row himmel "$inst" "$RELEASE_LATEST_TAG" behind "not a git checkout — update through the package manager or the next release tarball"
            else
                _ver_row himmel "$inst" "$RELEASE_LATEST_TAG" current "not a git checkout"
            fi ;;
        3) _ver_row himmel "$inst" - n/a "no release has been published yet" ;;
        *) _ver_row himmel "$inst" - unknown "release lookup failed (${RELEASE_FAIL_REASON:-unknown})" ;;
    esac
}

check_pull() {
    local upstream behind ahead ahead_note
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
    if ! UPDATE_CHANNEL=$(_resolve_update_channel); then
        return 2
    fi
    if [ -n "$UPDATE_CHANNEL" ]; then
        echo "branch:   $branch"
        echo "channel:  $UPDATE_CHANNEL"
        _channel_follow "$UPDATE_CHANNEL" check
        return $?
    fi
    git fetch --quiet origin 2>/dev/null || {
        echo "update --check: could not reach origin (offline or no remote configured)."
        _ver_row himmel "$(_ver_describe)" - unknown "could not reach origin"
        return 10
    }
    upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || {
        echo "update --check: no upstream configured for branch '$branch'."
        _ver_row himmel "$(_ver_describe)" - unknown "no upstream configured for branch '$branch'"
        return 11
    }
    behind=$(git rev-list --count "HEAD..$upstream" 2>/dev/null || echo "?")
    ahead=$(git rev-list --count "$upstream..HEAD" 2>/dev/null || echo "?")
    echo "branch:   $branch"
    echo "upstream: $upstream"
    echo "behind:   $behind"
    echo "ahead:    $ahead"
    if [ "$behind" = "0" ]; then
        echo "status:   up to date — nothing to pull."
        STATUS_pull="up-to-date"; DETAIL_pull="up to date"
        ahead_note=""
        case "$ahead" in 0|"?") ;; *) ahead_note="ahead $ahead" ;; esac
        _ver_row himmel "$(_ver_describe)" "$(_ver_describe "$upstream")" current "$ahead_note"
    elif [ "$behind" != "?" ]; then
        echo "status:   $behind commit(s) behind — run /himmel-ops:himmel-update (or bash scripts/himmel-update.sh) to pull."
        STATUS_pull="skipped"; DETAIL_pull="$behind commit(s) behind — run without --check to pull"
        _ver_row himmel "$(_ver_describe)" "$(_ver_describe "$upstream")" behind "$behind commit(s) behind $upstream"
    else
        STATUS_pull="skipped"; DETAIL_pull="unknown (git rev-list failed)"
        _ver_row himmel "$(_ver_describe)" - unknown "git rev-list failed"
    fi
    return 0
}

print_versions_table() {
    local id row inst avail state note behind=0 unknown=0
    echo ""
    echo "==> himmel ecosystem versions (read-only — nothing was pulled, rebuilt, restarted or upgraded)"
    printf '    %-14s %-8s %-30s %-30s %s\n' component state installed available note
    for id in himmel plugins jira_cli qmd_fork hermes luna_template node npm bun; do
        row=$(grep "^$id|" "$VER_FILE" 2>/dev/null | tail -1 || true)
        if [ -n "$row" ]; then
            IFS='|' read -r _ inst avail state note <<EOF
$row
EOF
        else
            inst="-"; avail="-"; state="n/a"; note=""
            case "$id" in
                jira_cli)      note="$DETAIL_jira_cli" ;;
                qmd_fork)      note="$DETAIL_qmd_fork" ;;
                hermes)        note="$DETAIL_hermes" ;;
                luna_template) note="$DETAIL_luna_template" ;;
            esac
        fi
        [ "$state" = "behind" ] && behind=$((behind + 1))
        [ "$state" = "unknown" ] && unknown=$((unknown + 1))
        printf '    %-14s %-8s %-30s %-30s %s\n' "$id" "$state" "$inst" "$avail" "$note"
    done
    local extra_ids
    extra_ids=$(cut -d'|' -f1 "$VER_FILE" 2>/dev/null | grep -vxE 'himmel|plugins|jira_cli|qmd_fork|hermes|luna_template|node|npm|bun|pm' | awk '!seen[$0]++')
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        row=$(grep "^$id|" "$VER_FILE" | tail -1)
        IFS='|' read -r _ inst avail state note <<EOF
$row
EOF
        [ "$state" = "behind" ] && behind=$((behind + 1))
        [ "$state" = "unknown" ] && unknown=$((unknown + 1))
        printf '    %-14s %-8s %-30s %-30s %s\n' "$id" "$state" "$inst" "$avail" "$note"
    done <<EOF
$extra_ids
EOF
    echo ""
    echo "    $behind behind, $unknown undetermined."
    [ "$behind" -eq 0 ] || return 1
    [ "$unknown" -eq 0 ] || return 3
    return 0
}

sync_probe_tools() {
    local rc=0
    _sync_probe_tools "$1" || rc=$?
    _report_behind_pin rtk "$1"
    if [ "$rc" = 1 ]; then
        case "$PROBE_TOOL_ROWS" in *'|failed|'*) ;; *) rc=0 ;; esac
    fi
    return "$rc"
}

_sync_probe_tools() {
    local mode="$1" registry guard upgrader entries drift_out
    local name unattended line latest inst manual out rc failed=0
    registry="${DRIFT_REGISTRY:-$ROOT/scripts/upstreams.json}"
    guard="$ROOT/scripts/check-plugin-drift.sh"
    upgrader="$ROOT/scripts/upstreams/apply-tool-upgrade.sh"
    echo ""
    echo "==> probe-mode station tools"
    if [ ! -f "$registry" ] || [ ! -f "$guard" ] || [ ! -f "$upgrader" ] || ! command -v python3 >/dev/null 2>&1; then
        echo "    skip: registry, drift guard, apply-tool-upgrade.sh or python3 not available."
        return 0
    fi
    entries=$(python3 - "$registry" <<'PY' 2>/dev/null | tr -d '\r'
import json, sys
try:
    reg = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(3)
for e in reg.get("entries", []):
    up = e.get("upgrade")
    if e.get("kind") == "tag_release" and e.get("mode") == "probe" and isinstance(up, dict) and up.get("command"):
        print("%s\x1f%s" % (e.get("name", ""), "true" if up.get("unattended") is True else "false"))
PY
) || {
        echo "    registry unreadable ($registry) — probe tools undetermined."
        _probe_tool_row registry skipped "unreadable: $registry"
        _ver_row registry - - unknown "unreadable: $registry"
        return 0
    }
    if [ -z "$entries" ]; then
        echo "    none declared in the registry."
        return 0
    fi
    echo "    checking $(printf '%s\n' "$entries" | grep -c .) tools against upstream..."
    while IFS=$'\x1f' read -r name unattended; do
        [ -n "$name" ] || continue
        drift_out=$(bash "$guard" --only "$name" 2>&1 </dev/null) || true
        line=$(printf '%s\n' "$drift_out" | grep -F -- "  $name: " | head -1)
        case "$line" in
            "  $name: CURRENT"*)
                inst=$(printf '%s' "$line" | sed -n 's/.*installed \([^ )]*\).*/\1/p')
                echo "    $name: current (${inst:--})"
                _probe_tool_row "$name" up-to-date "${inst:-current}"
                _ver_row "$name" "${inst:--}" "${inst:--}" current
                continue ;;
            "  $name: BEHIND"*) ;;
            *)
                inst="${line#*"$name": }"
                if [ -z "$line" ]; then
                    if [ "$name" = rtk ] && ! command -v rtk >/dev/null 2>&1; then
                        inst="not installed"
                    elif ! command -v gh >/dev/null 2>&1; then
                        inst="latest release not checked: gh is not installed"
                    elif ! gh auth status >/dev/null 2>&1; then
                        inst="latest release not checked: gh is not signed in"
                    else
                        inst="latest release not checked: the drift check printed no line for $name"
                    fi
                fi
                _probe_tool_row "$name" skipped "$inst"
                case "$line" in
                    *"not installed"*) _ver_row "$name" - - n/a "not installed" ;;
                    *)                 _ver_row "$name" - - unknown "$inst" ;;
                esac
                continue ;;
        esac
        latest=$(printf '%s' "$line" | sed -n 's/.*latest tag v\{0,1\}\([^;) ]*\).*/\1/p')
        inst=$(printf '%s' "$line" | sed -n 's/.*installed \([^ )]*\).*/\1/p')
        manual="bash scripts/upstreams/apply-tool-upgrade.sh $name $latest"
        echo "    $name: behind ($inst -> $latest)"
        if [ "$unattended" != "true" ]; then
            echo "    $name $inst -> $latest is operator-gated (upgrade.unattended is not true); run: $manual"
            _probe_tool_row "$name" skipped "$inst -> $latest operator-gated — run: $manual"
            _ver_row "$name" "$inst" "$latest" behind "operator-gated — run: $manual"
            continue
        fi
        _ver_row "$name" "$inst" "$latest" behind "run /himmel-ops:himmel-update to upgrade"
        if [ "$mode" = "check" ]; then
            _probe_tool_row "$name" skipped "$inst -> $latest update available — run without --check to upgrade"
            continue
        fi
        rc=0
        out=$(bash "$upgrader" "$name" "$latest" --unattended 2>&1 </dev/null) || rc=$?
        case "$rc" in
            0) echo "    $name: upgraded ($inst -> $latest)"
               _probe_tool_row "$name" updated "$(printf '%s\n' "$out" | grep '^UPGRADE ' | tail -1 | cut -d' ' -f3-)" ;;
            1) _probe_tool_row "$name" up-to-date "$(_last_line_trimmed "$out")" ;;
            3) _probe_tool_row "$name" skipped "$(_last_line_trimmed "$out")" ;;
            *)
                failed=1
                echo "    $name upgrade failed (rc=$rc) — $(_last_line_trimmed "$out")"
                echo "    retry by hand: $manual"
                _probe_tool_row "$name" failed "rc=$rc — $(_last_line_trimmed "$out")" ;;
        esac
    done <<EOF
$entries
EOF
    return "$failed"
}

_probe_tool_row() { PROBE_TOOL_ROWS="${PROBE_TOOL_ROWS}$1|$2|${3//|//}"$'\n'; }

sync_graphify() {
    local lib="$ROOT/scripts/lib/graphify-bin.sh"
    echo "==> graphify pin sync"
    echo "    (skips while a live Claude session holds graphify-mcp; to clear it, reconnect /mcp or quit the holders, then re-run: bash scripts/himmel-update.sh --graphify-only — e.g. with no session live, from a scheduled slot)"
    if [ ! -f "$lib" ]; then
        echo "    skip: graphify-bin.sh not found ($lib)."
        return 0
    fi
    if ! command -v uv >/dev/null 2>&1; then
        local uv_hint
        if [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then
            uv_hint="brew install uv"
        else
            uv_hint="bash scripts/machine-setup/ubuntu.sh   (installs the checksum-pinned uv)"
        fi
        echo "    WARNING: uv not on PATH — graphify is uv-managed and will NOT install or update"
        echo "    on this machine until uv is installed. Install uv: $uv_hint   (see docs/setup/new-machine.md)"
        STATUS_graphify="skipped"; DETAIL_graphify="uv missing — $uv_hint"
        return 0
    fi
    # shellcheck source=lib/graphify-bin.sh
    # shellcheck disable=SC1090,SC1091
    if ! . "$lib" 2>/dev/null; then
        echo "    warn: could not load graphify-bin.sh (non-fatal)." >&2
        return 0
    fi
    graphify_update || echo "    warn: graphify pin sync did not complete — see the message above for the resulting state." >&2
    local skip_summary
    skip_summary="$(graphify_pin_skip_summary)"
    if [ -n "$skip_summary" ]; then
        STATUS_graphify="skipped"
        DETAIL_graphify="$skip_summary — pin NOT advanced; clear: bash scripts/himmel-update.sh --graphify-only (no live session)"
    fi
    graphify_price_hooks
    return 0
}

GRAPH_MAX_BEHIND=150
sync_graph() {
    local mode="${1:-apply}" remote="${HIMMEL_UPDATE_GRAPH_REMOTE:-origin}"
    local max="${HIMMEL_UPDATE_GRAPH_MAX_BEHIND:-$GRAPH_MAX_BEHIND}"
    local out="$ROOT/graphify-out" cfg="$HOME/.himmel/config.json"
    local host_re='(/Users/|[A-Za-z]:\\Users\\|[A-Za-z]:/Users/|\\Users\\|/home/[^/]+/|(^|[/\\])AppData([/\\]|$)|/tmp/claude-[0-9]+/|/var/folders/)'
    local ls_out ls_rc=0 fetched bac gbac short stage="" lock f snap seeded
    local -a snap_paths
    echo "==> graph-data fetch (the published himmel graph)"
    case "$max" in ''|*[!0-9]*) max=$GRAPH_MAX_BEHIND ;; esac
    _graph_ast_only() {
        [ -z "$stage" ] || rm -rf "$stage"
        echo "    $1 — staying AST-only, graphify-out/ untouched"
        STATUS_graph="skipped"; DETAIL_graph="AST-only: $1"
    }
    local role chk gc="$ROOT/scripts/himmelctl/lib/graph-choices.js"
    role="$(node "$gc" role 2>/dev/null)" || role=""
    case "$role" in
        publisher)
            echo "    skip: this station runs its own semantic pass (graphify.semantic_api_ok in $cfg)"
            STATUS_graph="skipped"; DETAIL_graph="this station builds its own semantic graph"
            return 0 ;;
        adopter) ;;
        unreadable)
            chk="$(node "$gc" check 2>/dev/null)" || chk=""
            if ! grep -qx 'cause=symlink' <<< "$chk" || grep -qx 'linked=publisher' <<< "$chk" || ! grep -qx 'footprint=none' <<< "$chk"; then
                echo "    skip: the graph config cannot be read ($(grep -m 1 '^cause=' <<< "$chk" || echo cause=unknown)); not pulling over this station's graph"
                STATUS_graph="skipped"; DETAIL_graph="the graph config in $cfg cannot be read"
                return 0
            fi ;;
        *)
            echo "    skip: the station's graph role could not be read ($gc); not pulling over this station's graph"
            STATUS_graph="skipped"; DETAIL_graph="the graph role could not be read"
            return 0 ;;
    esac
    ls_out=$(git -C "$ROOT" ls-remote --exit-code "$remote" refs/heads/graph-data 2>/dev/null) || ls_rc=$?
    case "$ls_rc" in
        0) ;;
        2) _graph_ast_only "no graph-data branch on $remote"; return 0 ;;
        *) _graph_ast_only "could not reach $remote (ls-remote exit $ls_rc)"; return 0 ;;
    esac
    if [ "$mode" = "check" ]; then
        echo "    would fetch graph-data ${ls_out%%[[:space:]]*} from $remote and install it if it was built at most $max commits behind HEAD, on an ancestor"
        STATUS_graph="skipped"; DETAIL_graph="check: graph-data ${ls_out:0:12} available, nothing fetched"
        return 0
    fi
    git -C "$ROOT" fetch --quiet --no-tags "$remote" refs/heads/graph-data 2>/dev/null \
        || { _graph_ast_only "git fetch $remote graph-data failed"; return 0; }
    fetched="${ls_out%%[[:space:]]*}"
    git -C "$ROOT" rev-parse --verify --quiet "$fetched^{commit}" >/dev/null \
        || { _graph_ast_only "the fetched graph-data is not a commit"; return 0; }
    bac=$(git -C "$ROOT" show "$fetched:built_at_commit" 2>/dev/null | head -n 1) || bac=""
    [[ "$bac" =~ ^[0-9a-fA-F]{7,40}$ ]] || { _graph_ast_only "graph-data has no valid built_at_commit"; return 0; }
    short="${bac:0:12}"
    local apart rel="behind HEAD" range="$bac..HEAD"
    if ! git -C "$ROOT" merge-base --is-ancestor "$bac" HEAD 2>/dev/null; then
        rel="ahead of HEAD"; range="HEAD..$bac"
        { git -C "$ROOT" fetch --quiet --no-tags "$remote" +refs/heads/main:refs/himmel/graph-main 2>/dev/null \
            && git -C "$ROOT" merge-base --is-ancestor "$bac" refs/himmel/graph-main 2>/dev/null \
            && git -C "$ROOT" merge-base --is-ancestor HEAD "$bac" 2>/dev/null; } \
            || { _graph_ast_only "the graph was built at $short, which is not an ancestor of HEAD nor a newer commit of $remote main"; return 0; }
    fi
    apart=$(git -C "$ROOT" rev-list --count "$range" 2>/dev/null) || apart=""
    case "$apart" in ''|*[!0-9]*) _graph_ast_only "could not count the commits between HEAD and $short"; return 0 ;; esac
    [ "$apart" -le "$max" ] || { _graph_ast_only "the graph was built at $short, $apart commits $rel (limit $max)"; return 0; }
    mkdir -p "$out" || { _graph_ast_only "could not create $out"; return 0; }
    # prim-ok: the staging dir must sit inside graphify-out/ so each install step is a same-filesystem rename
    stage=$(mktemp -d "$out/.graph-fetch.XXXXXX") || { _graph_ast_only "could not create a staging dir in $out"; return 0; }
    local packed="" why listed
    listed=$(git -C "$ROOT" ls-tree --name-only "$fetched" graph.json.gz 2>/dev/null) \
        || { _graph_ast_only "the graph-data tree could not be read"; return 0; }
    if [ -n "$listed" ]; then
        packed=1
        for f in graph.json.gz graph.json.sha256; do
            git -C "$ROOT" show "$fetched:$f" > "$stage/$f" 2>/dev/null \
                || { _graph_ast_only "graph-data has no $f"; return 0; }
        done
        python3 -c 'import hashlib,sys,zlib
packed, sums, out, cap = sys.argv[1:5]
def stop(text):
    print(text)
    sys.exit(1)
want = dict(reversed(l.split()) for l in open(sums, encoding="ascii", errors="replace") if len(l.split()) == 2)
body = open(packed, "rb").read()
if want.get("graph.json.gz") != hashlib.sha256(body).hexdigest():
    stop("graph.json.gz does not match its checksum")
unz = zlib.decompressobj(31)
got = hashlib.sha256()
size = 0
with open(out, "wb") as fh:
    while not unz.eof:
        try:
            part = unz.decompress(body, 1 << 20)
        except zlib.error:
            stop("graph.json.gz is damaged")
        body = unz.unconsumed_tail
        size += len(part)
        if size > int(cap):
            stop("graph.json.gz unpacks to more than %s bytes" % cap)
        got.update(part)
        fh.write(part)
        if not part and not body:
            break
if not unz.eof or unz.unused_data:
    stop("graph.json.gz is damaged")
if want.get("graph.json") != got.hexdigest():
    stop("the unpacked graph.json does not match its checksum")' "$stage/graph.json.gz" "$stage/graph.json.sha256" "$stage/graph.json" "${HIMMEL_UPDATE_GRAPH_MAX_BYTES:-536870912}" > "$stage/.unpack" 2>/dev/null \
            || { why=$(head -n 1 "$stage/.unpack" 2>/dev/null); _graph_ast_only "${why:-could not unpack graph.json.gz}"; return 0; }
    fi
    for f in graph.json GRAPH_REPORT.md manifest.json; do
        if [ "$f" != graph.json ] || [ -z "$packed" ]; then
            git -C "$ROOT" show "$fetched:$f" > "$stage/$f" 2>/dev/null \
                || { _graph_ast_only "graph-data has no $f"; return 0; }
        fi
        local hp_rc=0
        grep -Eq -- "$host_re" "$stage/$f" || hp_rc=$?
        if [ "$hp_rc" = 0 ]; then
            _graph_ast_only "the fetched $f holds a host path (rule host-path)"; return 0
        elif [ "$hp_rc" != 1 ]; then
            _graph_ast_only "the fetched $f could not be searched for host paths (grep exit $hp_rc)"; return 0
        fi
    done
    gbac=$(bash "$ROOT/scripts/graphify/check-graph-freshness.sh" --out "$stage" --print-built-at 2>/dev/null) || gbac=""
    [ "$gbac" = "$bac" ] || { _graph_ast_only "the fetched graph.json was not built at the commit graph-data names"; return 0; }
    printf '%s\n' "$bac" > "$stage/.graphify_published" || { _graph_ast_only "could not write the install marker"; return 0; }
    lock="$out/.promote.lock"
    # prim-ok: the lock must be the mkdir directory ast-update.sh and semantic-update.sh take; with_lock's flock record would not exclude them
    if ! mkdir "$lock" 2>/dev/null; then
        _graph_ast_only "another graph refresh holds $lock; the next update retries"; return 0
    fi
    printf '%s\n' "himmel-update-$$" > "$lock/owner" 2>/dev/null || true
    if ! date -u +%s > "$lock/acquired" 2>/dev/null; then
        rm -rf "$lock"
        _graph_ast_only "could not stamp $lock"; return 0
    fi
    for f in graph.json GRAPH_REPORT.md manifest.json .graphify_published; do
        if ! mv -f "$stage/$f" "$out/$f"; then
            rm -rf "$lock"
            _graph_ast_only "could not install $f (graphify-out/ may be partly updated; the next update retries)"; return 0
        fi
    done
    rm -rf "$lock" "$stage"; stage=""
    snap_paths=('*.md')
    for f in .graphifyignore .graphify-corpus-ignore; do
        if git -C "$ROOT" cat-file -e "$bac:$f" 2>/dev/null; then snap_paths+=("$f"); fi
    done
    seeded=0
    # prim-ok: the himmel-update suites run a copy of this script in a clone with no prim.sh
    if snap=$(mktemp -d "${TMPDIR:-/tmp}/himmel-graph-seed.XXXXXX"); then
        if git -C "$ROOT" archive --format=tar "$bac" -- "${snap_paths[@]}" 2>/dev/null | tar -x -C "$snap" 2>/dev/null \
            && GRAPHIFY_OUT="$out" bash "$ROOT/scripts/graphify/semantic-update.sh" --name himmel --corpus-root "$snap" \
                --corpus-class himmel-code --seed-manifest >/dev/null 2>&1; then
            seeded=1
        fi
        rm -rf "$snap"
    fi
    if [ "$seeded" -eq 1 ]; then
        echo "    installed the graph built at $short ($apart commits $rel); the local semantic pass is skipped"
        STATUS_graph="updated"; DETAIL_graph="installed graph built at $short, $apart $rel; semantic pass skipped"
    else
        echo "    installed the graph built at $short, but could not mark the semantic pass skipped (semantic-update.sh --seed-manifest failed)" >&2
        STATUS_graph="updated"; DETAIL_graph="installed graph built at $short; semantic pass NOT marked skipped"
    fi
    return 0
}

_semver_cmp() {
    [ -n "$1" ] && [ -n "$2" ] || return 2
    command -v python3 >/dev/null 2>&1 || return 2
    python3 - "$1" "$2" <<'PY' 2>/dev/null || return $?
import re, sys
def key(v):
    v = v.strip().lstrip('vV')
    # Build metadata is not ordering information (semver) -- drop it.
    v = v.split('+', 1)[0]
    # Split the PRERELEASE off before touching the numeric core, so the two are
    # never confused. Splitting the whole string on [.\-+] at once was the bug
    # behind two earlier rounds: it flattened '1.2.3-beta' and '1.custom' into
    # the same shape, so the numeric validation could not tell a legitimate
    # prerelease qualifier from a garbage component.
    core, _, pre = v.partition('-')
    nums = core.split('.')
    # REJECT a core with more components than we compare, rather than silently
    # discarding the tail: truncating would make '1.2.3.4' and '1.2.3.5' compare
    # EQUAL, suppressing a roll that is genuinely needed. Same fail-loud rule as
    # the non-numeric case below -- an unrecognised shape is cannot-compare,
    # never a guess.
    if len(nums) > 3:
        sys.exit(2)
    # EVERY component of the numeric core must be numeric -- not just the
    # leading one. Validating only nums[0] let '1.custom' through: the tail
    # degraded to 0, giving (1,0,0), which read as behind a real pin and rolled
    # the host anyway.
    if not nums or not all(re.match(r'^\d+$', p) for p in nums):
        sys.exit(2)
    nums = (nums + ['0', '0', '0'])[:3]
    # A prerelease sorts BELOW the same stable version (semver), so an installed
    # '7.2.142-rc1' is correctly BEHIND a stable '7.2.142' pin and gets rolled
    # forward. That is convergence onto the pin, not a downgrade: the registry
    # entry tracks stable tags with prereleases excluded, so the pin is always
    # stable and a prerelease install is strictly older than it. Two
    # prereleases of the same core compare EQUAL here, which resolves to
    # "not behind" -> leave alone, the safe direction.
    return tuple(int(p) for p in nums) + (0 if pre else 1,)
sys.exit(0 if key(sys.argv[1]) < key(sys.argv[2]) else 1)
PY
}

_vm_proof_gate() {
    local step="$1" lib="$ROOT/scripts/lib/vm-mode.sh" route rc ack="${HIMMEL_UPDATE_VM_ACK:-}"
    if [ -f "$lib" ]; then
        # shellcheck source=lib/vm-mode.sh
        . "$lib"
        route="$(vm_proof_route)"; rc=$?
    else
        route="fix-config: $lib not found"; rc=2
    fi
    case "$rc" in
        0)  echo "    VM-proof route: $route"; return 0 ;;
        1)  if [ "${only_item:-}" = "$step" ] && [ -n "$ack" ] && [ -e "$ack" ]; then
                echo "    vm.mode=none: operator ack via HIMMEL_UPDATE_VM_ACK, rollback point $ack — rolling."
                echo "          if the roll misbehaves, restore from that rollback point."
                return 0
            fi
            echo "    HELD: vm.mode=none — no VM can prove this roll, so it never auto-rolls." >&2
            if [ -n "$ack" ] && [ ! -e "$ack" ]; then
                echo "          HIMMEL_UPDATE_VM_ACK=$ack does not exist — take the rollback point first." >&2
            fi
            echo "          to roll it: take a rollback point (a snapshot or a backup of the touched paths), then" >&2
            echo "          HIMMEL_UPDATE_VM_ACK=<rollback point> bash scripts/himmel-update.sh --only $step" >&2
            return 1 ;;
        *)  echo "    HELD: vm.mode config error — ${route#fix-config: }" >&2
            echo "          no roll and no operator-ack route until ~/.himmel/config.json is fixed (docs/setup/vm-mode.md)." >&2
            return 2 ;;
    esac
}

sync_marketplaces() {
    local mode="${1:-apply}"
    local helper="$ROOT/scripts/upstreams/update-marketplaces.sh"
    echo "==> installed marketplaces catch-up"
    if [ ! -f "$helper" ]; then
        echo "    skip: update-marketplaces.sh not found ($helper)."
        return 0
    fi
    if [ "$mode" = "check" ]; then
        HIMMEL_UPDATE_CLAUDE_BIN="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}" bash "$helper" --check || true
        return 0
    fi
    local names="" due="" n results rc=0 name verdict n_deferred=0
    names="$(HIMMEL_UPDATE_CLAUDE_BIN="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}" bash "$helper" --check 2>/dev/null | sed -n 's/^    \([^ ]\{1,\}\)$/\1/p')" || names=""
    if [ -n "$names" ]; then
        while IFS= read -r n; do
            [ -n "$n" ] || continue
            if _ext_due "mkt:$n"; then
                due="$due $n"
            else
                n_deferred=$((n_deferred + 1))
                _ext_note "mkt:$n"
            fi
        done <<EOF
$names
EOF
        if [ -z "$due" ]; then
            echo "    $n_deferred manual-tier marketplace(s) refreshed within the TTL; --refresh-external forces."
            return 0
        fi
    fi
    results="$(mktemp -t himmel-mkt-results.XXXXXX)" || results=""
    # shellcheck disable=SC2086
    HIMMEL_UPDATE_MKT_RESULTS="$results" HIMMEL_UPDATE_CLAUDE_BIN="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}" bash "$helper" $due || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "    warn: one or more marketplaces did not update — see above (the others were still attempted)." >&2
    fi
    if [ -n "$results" ]; then
        while IFS=' ' read -r name verdict; do
            [ -n "$name" ] || continue
            if [ "$verdict" = ok ]; then _ext_set "mkt:$name" - ok; else _ext_set "mkt:$name" - failed; fi
        done < "$results"
        rm -f "$results"
    fi
    _ext_save
    return 0
}

_replace_keeping_link() {
    local src="$1" dest="$2" next
    while [ -L "$dest" ]; do
        next=$(readlink "$dest") || return 1
        case "$next" in
            /*) dest="$next" ;;
            *)  dest="$(dirname "$dest")/$next" ;;
        esac
    done
    if [ "$dest" != "$2" ]; then
        if ! { next=$(mktemp "$dest.new.XXXXXX") && cp -p "$src" "$next"; }; then
            echo "    warn: could not strip the install's enabledPlugins keys from $2 (its link target's directory is not writable)." >&2
            return 1
        fi
        rm -f "$src"
        src="$next"
    fi
    mv "$src" "$dest"
}

_journal_install_enables() {
    local journal="$1" before="$2" keys="$3" old=/dev/null next had_file=true
    [ -n "$before" ] || had_file=false
    if [ -f "$journal" ]; then old="$journal"; fi
    next=$(mktemp "$journal.XXXXXX") || return 1
    if jq -n --argjson keys "$keys" --argjson had_file "$had_file" --slurpfile b "${before:-/dev/null}" --slurpfile o "$old" '
            ($b[0] // {}) as $pre | $o[0] as $prev
            | ($keys | map({key: ., value: $pre.enabledPlugins[.]}) | from_entries) as $now
            | {had_file: (if $prev then $prev.had_file else $had_file end),
               had_map: (if $prev then $prev.had_map else ($pre | has("enabledPlugins")) end),
               prior: ($now + ($prev.prior // {}))}' > "$next" \
        && mv "$next" "$journal"; then
        return 0
    fi
    rm -f "$next"
    return 1
}

_strip_install_enables() {
    local settings="$1" before="$2" journal="$3" tmp="" done_ok=0
    if [ ! -f "$settings" ]; then
        done_ok=1
    elif tmp=$(mktemp "$settings.strip.XXXXXX") && cp -p "$settings" "$tmp" \
        && jq --slurpfile j "$journal" '
            reduce ($j[0].prior | to_entries[]) as $e (.;
                if .enabledPlugins[$e.key] == true
                then (if $e.value == null then del(.enabledPlugins[$e.key]) else .enabledPlugins[$e.key] = $e.value end)
                else . end)
            | if .enabledPlugins == {} and ($j[0].had_map | not) then del(.enabledPlugins) else . end' \
            "$settings" > "$tmp"; then
        if jq -e '.had_file | not' "$journal" >/dev/null && jq -e '. == {}' "$tmp" >/dev/null; then
            rm -f "$settings" "$tmp" && done_ok=1
        elif [ -n "$before" ] && [ "$(jq -cS . "$tmp")" = "$(jq -cS . "$before")" ]; then
            rm -f "$tmp"
            _replace_keeping_link "$before" "$settings" && done_ok=1
        elif [ "$(jq -cS . "$tmp")" = "$(jq -cS . "$settings")" ]; then
            rm -f "$tmp" && done_ok=1
        elif _replace_keeping_link "$tmp" "$settings"; then
            done_ok=1
        else
            rm -f "$tmp"
        fi
    else
        if [ -n "$tmp" ]; then rm -f "$tmp"; fi
        echo "    warn: could not strip the install's enabledPlugins keys from $settings." >&2
    fi
    if [ "$done_ok" = 1 ]; then rm -f "$journal"; fi
    if [ -n "$before" ]; then rm -f "$before"; fi
}

_record_installed_plugins() {
    local settings="$1" mp_name="$2" pre="$3" spec="$4"
    (
        # shellcheck source=lib/provenance.sh
        . "$ROOT/scripts/lib/provenance.sh" && ledger=$(prov_ledger_path) || exit 1
        [ -f "$ledger" ] || exit 0
        # shellcheck source=lib/provenance-identity.sh
        . "$ROOT/scripts/lib/provenance-identity.sh" || exit 1
        prov_begin --writer himmel-update.sh || exit 1
        bad=0
        unit=$(jq -nc --arg u "$spec" --arg m "$mp_name" '{unit:$u, fields:{cli_scope:"user", marketplace:$m, project_path:""}}')
        token=$(prov_identity_live plugin "$unit" 2>/dev/null) || token=""
        case "$token" in *[!0-9a-f]*) token="" ;; esac
        ids=()
        [ "${#token}" -ne 64 ] || ids=(--post-text "$token" --field identity_v=1)
        prov_record register plugin "$settings" --unit "$spec" --scope user --class code --row plugins \
            --field 'cli_scope="user"' --field "preexisted=$pre" --field "marketplace=$(jq -nc --arg v "$mp_name" '$v')" \
            --field 'project_path=""' --writer himmel-update.sh ${ids[@]+"${ids[@]}"} || bad=1
        prov_end "$([ "$bad" = 0 ] && echo ok || echo partial)" && exit "$bad"
    ) || echo "    warn: could not record $spec for uninstall; it will leave it installed unless an earlier install recorded it as himmel's." >&2
}

install_missing_himmel_plugins() {
    local mode="${1:-apply}"
    local claude_bin="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
    local settings="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
    local manifest="${HIMMEL_MARKETPLACE_JSON:-$ROOT/marketplace/.claude-plugin/marketplace.json}"
    local installed="${HIMMEL_INSTALLED_PLUGINS_JSON:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json}"
    echo "==> enabled @himmel plugins not yet installed"
    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH."
        return 0
    fi
    local journal="$settings.himmel-pending-strip"
    if [ -f "$journal" ]; then
        if [ "$mode" = "check" ]; then
            echo "    would finish an earlier run's enabledPlugins cleanup."
        else
            echo "    finishing an earlier run's enabledPlugins cleanup."
            if [ -f "$settings" ]; then
                jq -r --slurpfile j "$journal" '($j[0].prior | keys[]) as $k | select(.enabledPlugins[$k] == true and $j[0].prior[$k] != true)
                    | "    will revert \($k) (claude plugin enable \($k) restores it)"' "$settings" 2>/dev/null || true
            fi
            _strip_install_enables "$settings" "" "$journal"
        fi
    fi
    local recorded=0
    _user_records claude-plugins-pluginSet && recorded=1
    if [ ! -f "$manifest" ] || [ ! -f "$installed" ] || { [ "$recorded" = 1 ] && [ ! -f "$settings" ]; }; then
        echo "    skip: marketplace manifest, settings or installed-plugins state not found."
        return 0
    fi
    local user_on='{}' project_on='{}' dir f one
    if [ "$recorded" = 1 ]; then
        user_on=$(jq -c '.enabledPlugins // {}' "$settings" 2>/dev/null || echo '{}')
    fi
    while IFS= read -r dir; do
        [ -n "$dir" ] || continue
        one='{}'
        for f in "$dir/.claude/settings.json" "$dir/.claude/settings.local.json"; do
            [ -f "$f" ] || continue
            one=$(jq -c --argjson a "$one" '$a + (.enabledPlugins // {})' "$f" 2>/dev/null || printf '%s' "$one")
        done
        project_on=$(jq -cn --argjson a "$project_on" --argjson b "$one" '$a + ($b | with_entries(select(.value == true)))')
    done <<EOF
$(_listed_projects)
EOF
    local mp_name specs
    mp_name=$(jq -r '.name // "himmel"' "$manifest" 2>/dev/null | tr -d '\r' || true)
    [ -n "$mp_name" ] || mp_name="himmel"
    local profiles="$ROOT/scripts/lanes/plugin-profiles.json"
    jq -e . "$profiles" >/dev/null 2>&1 || profiles=/dev/null
    specs=$(jq -r --arg mp "$mp_name" --argjson u "$user_on" --argjson pj "$project_on" --slurpfile i "$installed" --slurpfile p "$profiles" '
        ($i[0].plugins | if type == "object" then . else empty end) as $have
        | ($u + $pj) as $on
        | (try ((($p[0].base // []) + ($p[0].floor // []) + [($p[0].profiles // {})[]? | (.enable // [])[]])
            | map({key: ., value: true}) | from_entries) catch {}) as $prof
        | .plugins[]?.name | (. + "@" + $mp) as $spec
        | select((if ($on | has($spec)) then $on[$spec] == true else $prof[$spec] == true end)
            and ($have | has($spec) | not))
        | $spec' "$manifest" 2>/dev/null | tr -d '\r' || true)
    if [ -z "$specs" ]; then
        echo "    none."
        return 0
    fi
    if [ "$mode" = "check" ]; then
        echo "    would install:"
        printf '%s\n' "$specs" | while IFS= read -r spec; do
            [ -n "$spec" ] && echo "      $spec"
        done
        return 0
    fi
    local failed="" before="" strip
    strip=$(printf '%s\n' "$specs" | jq -Rn --argjson u "$user_on" --argjson pj "$project_on" --argjson r "$recorded" \
        '[inputs | select(length > 0) | . as $k | select($r == 0 or (($pj | has($k)) and $u[$k] != true))]')
    if [ -f "$settings" ]; then
        if ! { before=$(mktemp "$settings.before.XXXXXX") && cp -p "$settings" "$before"; }; then
            if [ -n "$before" ]; then rm -f "$before"; fi
            echo "    warn: could not snapshot $settings; skipping plugin install." >&2
            return 0
        fi
    fi
    if [ "$strip" != "[]" ]; then
        if ! { mkdir -p "$(dirname "$journal")" && _journal_install_enables "$journal" "$before" "$strip"; }; then
            if [ -n "$before" ]; then rm -f "$before"; fi
            echo "    warn: could not record the enabledPlugins cleanup for $settings; skipping plugin install." >&2
            return 0
        fi
    fi
    local pre not_declared
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        pre=false
        if [ -f "$settings" ]; then
            not_declared=0
            jq -e --arg k "$spec" '(.enabledPlugins // {}) | has($k)' "$settings" >/dev/null 2>&1 || not_declared=$?
            if [ "$not_declared" -ne 1 ]; then pre=true; fi
            if [ "$not_declared" -gt 1 ]; then
                echo "    warn: could not read $settings before installing $spec; not claiming it as himmel's, so uninstall will leave it unless an earlier install recorded it as himmel's." >&2
            fi
        fi
        echo "    ==> claude plugin install $spec"
        if ! "$claude_bin" plugin install "$spec" </dev/null; then
            failed="$failed $spec"
            continue
        fi
        _record_installed_plugins "$settings" "$mp_name" "$pre" "$spec" </dev/null
    done <<EOF
$specs
EOF
    if [ "$strip" != "[]" ]; then
        _strip_install_enables "$settings" "$before" "$journal"
    elif [ -n "$before" ]; then
        rm -f "$before"
    fi
    if [ -n "$failed" ]; then
        echo "    warn: failed to install:$failed — run \`claude plugin install <spec>\` yourself." >&2
    fi
    return 0
}

UPD_REFRESH_EXTERNAL="${UPD_REFRESH_EXTERNAL:-0}"
UPD_EXT_ROWS=""
UPD_EXT_LOADED=0
UPD_EXT_DIRTY=0
UPD_EXT_TTL=86400
UPD_PLUG_CURRENT=0
UPD_PLUG_DEFERRED=0

_ext_file() {
    local profile=""
    [ -z "${CLAUDE_CONFIG_DIR:-}" ] || profile="-$(printf '%s' "$CLAUDE_CONFIG_DIR" | cksum | cut -d' ' -f1)"
    printf '%s/external-refresh%s.tsv' "$(_rs_state_dir)" "$profile"
}

_ext_load() {
    [ "$UPD_EXT_LOADED" -eq 0 ] || return 0
    UPD_EXT_LOADED=1
    local f h="${HIMMEL_UPDATE_EXTERNAL_TTL_HOURS:-24}"
    case "$h" in
        ''|*[!0-9]*)
            echo "    warn: HIMMEL_UPDATE_EXTERNAL_TTL_HOURS='$h' is not a whole number; using 24." >&2
            h=24 ;;
    esac
    UPD_EXT_TTL=$((10#$h * 3600))
    f="$(_ext_file)"
    UPD_EXT_ROWS=""
    [ ! -f "$f" ] || UPD_EXT_ROWS="$(cat "$f" 2>/dev/null)" || UPD_EXT_ROWS=""
}

_ext_field() {
    _ext_load
    printf '%s\n' "$UPD_EXT_ROWS" | awk -F'\t' -v i="$1" -v n="$2" '$1 == i {print $n; exit}'
}

_ext_due() {
    _ext_load
    [ "$UPD_REFRESH_EXTERNAL" != 1 ] || return 0
    [ "$UPD_EXT_TTL" -ne 0 ] || return 0
    local at
    at="$(_ext_field "$1" 3)"
    case "$at" in ''|*[!0-9]*) return 0 ;; esac
    [ $(($(date +%s) - at)) -ge "$UPD_EXT_TTL" ]
}

_ext_set() {
    _ext_load
    UPD_EXT_ROWS="$({ printf '%s\n' "$UPD_EXT_ROWS" | awk -F'\t' -v i="$1" '$1 != i && NF'; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(date +%s)" "$3"; })"
    UPD_EXT_TOUCHED="${UPD_EXT_TOUCHED:-}$1	"
    UPD_EXT_DIRTY=1
}

_ext_save() {
    [ "$UPD_EXT_DIRTY" -eq 1 ] || return 0
    local f tmp
    f="$(_ext_file)"
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
    tmp="$f.$$"
    if {
        { [ ! -f "$f" ] || T="${UPD_EXT_TOUCHED:-}" awk -F'\t' 'BEGIN{split(ENVIRON["T"], a, "\t"); for (k in a) set[a[k]]=1} NF && !($1 in set)' "$f"; } &&
        printf '%s\n' "$UPD_EXT_ROWS" | T="${UPD_EXT_TOUCHED:-}" awk -F'\t' 'BEGIN{split(ENVIRON["T"], a, "\t"); for (k in a) set[a[k]]=1} NF && ($1 in set)'
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$f"; then # prim-ok: the himmel-update suites run a copy of this script in a clone with no prim.sh
        UPD_EXT_DIRTY=0
        return 0
    fi
    rm -f "$tmp"
    echo "    warn: could not save $f; it is left as it was." >&2
}

_ext_note() {
    local state at ago left now
    state="$(_ext_field "$1" 4)"
    case "$state" in failed|stale|gone) ;; *) return 0 ;; esac
    at="$(_ext_field "$1" 3)"
    case "$at" in ''|*[!0-9]*) return 0 ;; esac
    now="$(date +%s)"
    ago=$(((now - at) / 3600))
    left=$(((UPD_EXT_TTL - (now - at) + 3599) / 3600))
    [ "$left" -ge 0 ] || left=0
    if [ "$state" != stale ]; then
        echo "    $1: last attempt failed ${ago}h ago (retry after ${left}h, --refresh-external forces)"
    else
        echo "    $1: still behind after the last attempt ${ago}h ago (retry after ${left}h, --refresh-external forces)"
    fi
}

_plugin_reg() {
    jq -r --arg k "$2" '(.plugins[$k] // []) as $e | ([$e[] | select(.scope == "user")][0]) as $u | ($u // $e[0] // {}) as $x
        | [(if $u != null then "1" else "0" end), ($x.version // ""), ($x.gitCommitSha // ""), ($x.installPath // "")] | join("|")' "$1" 2>/dev/null || true
}

_plugin_present() {
    local hu ip
    IFS='|' read -r hu _ _ ip <<<"$(_plugin_reg "$1" "$2")"
    [ "$hu" = 1 ] && { [ -z "$ip" ] || [ -d "$ip" ]; }
}

_sha_match() {
    local ver="$1" sha="$2" off="$3"
    [ -z "$sha" ] || { [ "$sha" = "$off" ]; return; }
    case "$ver" in ''|*[!0-9a-f]*) return 1 ;; esac
    [ "${#ver}" -ge 7 ] && [ "${#ver}" -le 40 ] && [ "${off#"$ver"}" != "$off" ]
}

_plugin_offered() {
    local spec="$1" name mp manifest="$ROOT/marketplace/.claude-plugin/marketplace.json" ent src v cfg known clone mj
    name="${spec%@*}"
    mp="${spec##*@}"
    if [ "$mp" = himmel ]; then
        [ -f "$manifest" ] || { echo none; return 0; }
        ent="$(jq -c --arg n "$name" '[.plugins[]? | select(.name == $n)][0] // empty' "$manifest" 2>/dev/null)" || ent=""
        [ -n "$ent" ] || { echo none; return 0; }
        src="$(jq -r '.source | if type == "string" then . else "" end' <<<"$ent" 2>/dev/null)" || src=""
        if [ -n "$src" ]; then
            v="$(jq -r '.version // empty' "$ROOT/marketplace/$src/.claude-plugin/plugin.json" 2>/dev/null)" || v=""
            if [ -n "$v" ]; then echo "want $v"; else echo none; fi
            return 0
        fi
        if [ "$(jq -r '.source | type' <<<"$ent" 2>/dev/null)" != object ]; then echo none; return 0; fi
        v="$(jq -r '.source.sha // empty' <<<"$ent" 2>/dev/null)" || v=""
        if [ -n "$v" ]; then echo "sha $v"; return 0; fi
        v="$(jq -r '.source.ref // empty' <<<"$ent" 2>/dev/null)" || v=""
        if [ -n "$v" ]; then echo "ref $v"; return 0; fi
        echo unknown
        return 0
    fi
    cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    known="$cfg/plugins/known_marketplaces.json"
    clone=""
    [ ! -f "$known" ] || clone="$(jq -r --arg m "$mp" '(.marketplaces // .)[$m].installLocation // empty' "$known" 2>/dev/null)" || clone=""
    [ -n "$clone" ] || clone="$cfg/plugins/marketplaces/$mp"
    mj="$clone/.claude-plugin/marketplace.json"
    [ -f "$mj" ] || { echo unknown; return 0; }
    ent="$(jq -c --arg n "$name" '[.plugins[]? | select(.name == $n)][0] // empty' "$mj" 2>/dev/null)" || ent=""
    [ -n "$ent" ] || { echo unknown; return 0; }
    v=""
    if [ "$(jq -r '.source | type' <<<"$ent" 2>/dev/null)" != object ]; then
        src="$(jq -r '.source | if type == "string" then . else "" end' <<<"$ent" 2>/dev/null)" || src=""
        [ -z "$src" ] || v="$(jq -r '.version // empty' "$clone/$src/.claude-plugin/plugin.json" 2>/dev/null)" || v=""
        [ -n "$v" ] || v="$(jq -r '.version // empty' <<<"$ent" 2>/dev/null)" || v=""
    fi
    if [ -n "$v" ]; then echo "want $v"; return 0; fi
    v="$(jq -r '.source | objects | if .sha then "sha " + .sha elif .ref then "ref " + .ref else empty end' <<<"$ent" 2>/dev/null)" || v=""
    echo "${v:-unknown}"
}

_plugin_due() {
    local spec="$1" installed="${2:-}" kind off hasuser="0" iv="" is="" ip="" rstate rpin verdict="ext" missing=0
    [ "$(_ext_field "$spec" 4)" != gone ] || return 0
    read -r kind off <<<"$(_plugin_offered "$spec")"
    off="${off:-}"
    [ "$kind" != none ] || return 1
    if [ -f "$installed" ]; then
        IFS='|' read -r hasuser iv is ip <<<"$(_plugin_reg "$installed" "$spec")"
        hasuser="${hasuser:-0}"
    else
        kind=unknown
    fi
    [ -z "$ip" ] || [ -d "$ip" ] || missing=1
    rstate="$(_ext_field "$spec" 4)"
    rpin="$(_ext_field "$spec" 2)"
    case "$kind" in
        want)
            if [ "$hasuser" != 1 ]; then
                case "$spec" in *@himmel) return 1 ;; esac
            elif [ "$missing" -eq 0 ] && { [ "$iv" = "$off" ] || [ "$(_node_vs_pin "$iv" "$off")" = ahead ]; }; then
                verdict=current
            else
                verdict=behind
            fi ;;
        sha)
            if [ "$hasuser" = 1 ]; then
                if _sha_match "$iv" "$is" "$off" && [ "$missing" -eq 0 ]; then verdict=current; else verdict=behind; fi
            fi ;;
        ref)
            if [ "$rpin" = "$off" ] && [ "$missing" -eq 0 ] && [ "$rstate" = ok ] && ! _ext_due "$spec"; then verdict=current; else verdict=behind; fi ;;
    esac
    case "$verdict" in
        current)
            UPD_PLUG_CURRENT=$((UPD_PLUG_CURRENT + 1))
            return 1 ;;
        behind)
            case "$rstate" in
                stale|failed)
                    if ! _ext_due "$spec" && { [ "$kind" = ref ] || [ "$rpin" = "$off" ]; }; then
                        UPD_PLUG_DEFERRED=$((UPD_PLUG_DEFERRED + 1))
                        _ext_note "$spec"
                        return 1
                    fi ;;
            esac
            return 0 ;;
    esac
    if _ext_due "$spec"; then return 0; fi
    UPD_PLUG_DEFERRED=$((UPD_PLUG_DEFERRED + 1))
    _ext_note "$spec"
    return 1
}

_plugin_moved() {
    local kind="$1" off="$2" b_ver="$3" b_sha="$4" installed="$5" spec="$6" ver sha ip
    IFS='|' read -r _ ver sha ip <<<"$(_plugin_reg "$installed" "$spec")"
    [ -z "$ip" ] || [ -d "$ip" ] || return 1
    [ -n "$ver$sha" ] || return 1
    case "$kind" in
        want) [ "$ver" = "$off" ] || [ "$(_node_vs_pin "$ver" "$off")" = ahead ] ;;
        sha) _sha_match "$ver" "$sha" "$off" ;;
        ref) [ "$sha" != "$b_sha" ] ;;
        *) [ "$sha" != "$b_sha" ] || [ "$ver" != "$b_ver" ] ;;
    esac
}

update_installed_plugins() {
    local mode="${1:-apply}"
    local claude_bin="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
    local settings="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
    echo "==> installed plugin version catch-up"
    if ! command -v "$claude_bin" >/dev/null 2>&1; then
        echo "    skip: claude CLI not on PATH."
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH (cannot enumerate installed plugins)."
        return 0
    fi
    if [ ! -f "$settings" ]; then
        echo "    skip: $settings not found."
        return 0
    fi
    local specs
    specs="$(jq -r '.enabledPlugins // {} | keys[]' "$settings" 2>/dev/null)" || {
        echo "    skip: could not read enabledPlugins from $settings."
        return 0
    }
    local installed="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
    if [ -n "$specs" ] && [ -f "$installed" ]; then
        local kept="" n_skipped=0 spec_i
        while IFS= read -r spec_i; do
            [ -n "$spec_i" ] || continue
            if jq -e --arg k "$spec_i" '(.plugins // {}) | has($k)' "$installed" >/dev/null 2>&1; then
                kept="$kept$spec_i
"
            elif jq -e '.plugins | type == "object"' "$installed" >/dev/null 2>&1; then
                n_skipped=$((n_skipped + 1))
            else
                kept="$kept$spec_i
"
            fi
        done <<EOF
$specs
EOF
        specs="$(printf '%s' "$kept" | sed '/^$/d')"
        [ "$n_skipped" -eq 0 ] || echo "    $n_skipped enabled plugin(s) not installed, skipped."
    fi
    local gone
    _ext_load
    gone="$(printf '%s\n' "$UPD_EXT_ROWS" | awk -F'\t' '$4 == "gone" {print $1}' | while IFS= read -r spec_i; do
        jq -e --arg k "$spec_i" '.enabledPlugins[$k] == false' "$settings" >/dev/null 2>&1 || printf '%s\n' "$spec_i"
    done)"
    [ -z "$gone" ] || specs="$(printf '%s\n%s\n' "$specs" "$gone" | awk 'NF && !seen[$0]++')"
    if [ -z "$specs" ]; then
        echo "    no remote-sourced plugins installed."
        return 0
    fi
    UPD_PLUG_CURRENT=0
    UPD_PLUG_DEFERRED=0
    local due="" spec
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        if [ "$(_ext_field "$spec" 4)" = gone ] && [[ "$(_plugin_reg "$installed" "$spec")" == 0\|* ]] \
            && jq -e --arg k "$spec" '.enabledPlugins[$k] == false' "$settings" >/dev/null 2>&1; then
            continue
        fi
        if _plugin_due "$spec" "$installed"; then
            due="$due$spec
"
        fi
    done <<EOF
$specs
EOF
    due="$(printf '%s' "$due" | sed '/^$/d')"
    if [ "$mode" = "check" ]; then
        if [ -z "$due" ]; then
            echo "    no plugin needs an update ($UPD_PLUG_CURRENT current, $UPD_PLUG_DEFERRED deferred (TTL))."
            return 0
        fi
        if upd_quiet; then
            echo "    would update $(printf '%s\n' "$due" | grep -c .) plugin(s) — names are in the log."
        else
            echo "    would update:"
        fi
        printf '%s\n' "$due" | sed 's/^/      /' | upd_detail
        return 0
    fi
    local failed="" out="" n_updated=0 n_behind=0 n_failed=0 kind off b_hu b_ver b_sha b_ip rstate rpin fpin rc here
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        read -r kind off <<<"$(_plugin_offered "$spec")"
        off="${off:-}"
        [ -f "$installed" ] || kind=unknown
        rstate="$(_ext_field "$spec" 4)"
        rpin="$(_ext_field "$spec" 2)"
        IFS='|' read -r b_hu b_ver b_sha _ <<<"$(_plugin_reg "$installed" "$spec")"
        fpin="${rpin:--}"
        case "$kind" in want|sha) fpin="$off" ;; esac
        set -- plugin update "$spec"
        if [ "$rstate" = gone ] && [ "${b_hu:-}" = 0 ]; then
            if out=$("$claude_bin" plugin install "$spec" </dev/null) && _plugin_present "$installed" "$spec"; then
                n_updated=$((n_updated + 1))
                _ext_set "$spec" - ok
            else
                printf '%s\n' "$out"
                failed="$failed $spec"
                n_failed=$((n_failed + 1))
                _ext_set "$spec" "$fpin" gone
            fi
            continue
        fi
        if [ "${b_hu:-0}" = 1 ]; then
            set -- "$@" --scope user
        fi
        printf '    ==> claude %s\n' "$*" | upd_detail
        rc=0
        out=$("$claude_bin" "$@" </dev/null) || rc=1
        if [ "$rc" -ne 0 ]; then
            failed="$failed $spec"
            n_failed=$((n_failed + 1))
            _ext_set "$spec" "$fpin" failed
            printf '    ==> claude %s failed:\n%s\n' "$*" "$out"
            continue
        fi
        [ -z "$out" ] || printf '%s\n' "$out" | upd_plugin_out
        if _plugin_moved "$kind" "$off" "$b_ver" "$b_sha" "$installed" "$spec"; then
            n_updated=$((n_updated + 1))
            if [ "$kind" = ref ]; then _ext_set "$spec" "$off" ok; else _ext_set "$spec" - ok; fi
            continue
        fi
        if [ -f "$installed" ] && [ "$(_plugin_reg "$installed" "$spec")" = "0|||" ]; then
            n_behind=$((n_behind + 1))
            echo "    still behind: the registry holds no record of $spec after the update"
            _ext_set "$spec" "$fpin" stale
            continue
        fi
        here=1
        IFS='|' read -r _ _ _ b_ip <<<"$(_plugin_reg "$installed" "$spec")"
        [ -z "$b_ip" ] || [ -d "$b_ip" ] || here=0
        if [ "$kind" = unknown ] && [ "$here" = 1 ]; then
            UPD_PLUG_CURRENT=$((UPD_PLUG_CURRENT + 1))
            _ext_set "$spec" - ok
            continue
        fi
        if [ "$kind" = ref ] && [ "$here" = 1 ] && { [ -z "$rstate" ] || [ "$rpin" = - ] || [ "$rpin" = "$off" ]; }; then
            UPD_PLUG_CURRENT=$((UPD_PLUG_CURRENT + 1))
            _ext_set "$spec" "$off" ok
            continue
        fi
        if [ "${b_hu:-0}" != 1 ]; then
            n_behind=$((n_behind + 1))
            echo "    still behind: $spec is not installed at user scope, so it is not reinstalled"
            _ext_set "$spec" "$fpin" stale
            continue
        fi
        if ! jq -e --arg k "$spec" --argjson here "$here" '.enabledPlugins[$k] == true and ($here == 0 or ((.pluginConfigs // {}) | has($k) | not))' "$settings" >/dev/null 2>&1; then
            n_behind=$((n_behind + 1))
            echo "    still behind: $spec is turned off or has saved options, so it is not reinstalled — by hand: claude plugin uninstall --keep-data $spec, then claude plugin install $spec (this turns it on and drops its options)"
            _ext_set "$spec" "$fpin" stale
            continue
        fi
        local man="$b_ip/.claude-plugin/plugin.json" opts=0 md="$b_ip/.claude-plugin" bare=0
        if [ -x "$b_ip" ] && [ ! -L "$md" ]; then
            if [ ! -e "$md" ] || { [ -x "$md" ] && [ ! -e "$man" ] && [ ! -L "$man" ]; }; then bare=1; fi
        fi
        if [ "$here" = 1 ] && [ -n "$b_ip" ] && [ "$bare" = 0 ] \
            && ! opts=$(jq -e 'def n: if . == null then 0 elif type == "object" then length else error("x") end; if type != "object" then false else (.userConfig | n) + ([.channels | if . == null then empty elif type == "array" then .[] else error("x") end | .userConfig | n] | add // 0) end' "$man" 2>/dev/null); then
            n_behind=$((n_behind + 1))
            echo "    still behind: $man cannot be read, so $spec is not reinstalled"
            _ext_set "$spec" "$fpin" stale
            continue
        fi
        if [ "$opts" != 0 ]; then
            n_behind=$((n_behind + 1))
            echo "    still behind: $spec takes options of yours, so it is not reinstalled — by hand: claude plugin uninstall --keep-data $spec, then claude plugin install $spec (a saved secret is dropped)"
            _ext_set "$spec" "$fpin" stale
            continue
        fi
        echo "    ==> reinstall $spec (the update did not move it to $off)"
        if [ "$here" = 1 ] && ! out=$("$claude_bin" plugin uninstall --keep-data "$spec" </dev/null); then
            printf '%s\n' "$out"
            echo "    ERROR: uninstall of $spec failed; it stays installed at its old version." >&2
            chain_rc=1
            n_failed=$((n_failed + 1))
            _ext_set "$spec" "$fpin" failed
            continue
        fi
        if ! out=$("$claude_bin" plugin install "$spec" </dev/null) \
            && ! out=$("$claude_bin" plugin install "$spec" </dev/null); then
            printf '%s\n' "$out"
            echo "    ERROR: the reinstall of $spec failed — run: claude plugin install $spec" >&2
            chain_rc=1
            n_failed=$((n_failed + 1))
            if [ "$here" = 1 ]; then _ext_set "$spec" "$fpin" gone; else _ext_set "$spec" "$fpin" failed; fi
            continue
        fi
        [ -z "$out" ] || printf '%s\n' "$out" | upd_plugin_out
        IFS='|' read -r _ _ _ b_ip <<<"$(_plugin_reg "$installed" "$spec")"
        if _plugin_moved "$kind" "$off" "$b_ver" "$b_sha" "$installed" "$spec" \
            || { [ "$kind" = ref ] && [ "$here" = 0 ] && [ -d "$b_ip" ] && { [ -z "$rstate" ] || [ "$rpin" = - ] || [ "$rpin" = "$off" ]; }; }; then
            n_updated=$((n_updated + 1))
            if [ "$kind" = ref ]; then _ext_set "$spec" "$off" ok; else _ext_set "$spec" - ok; fi
        else
            n_behind=$((n_behind + 1))
            echo "    still behind: $spec is at '${b_ver:-?}'${b_sha:+ ($b_sha)}, the marketplace offers $off"
            if [ "$kind" = ref ]; then _ext_set "$spec" "${rpin:--}" stale; else _ext_set "$spec" "$off" stale; fi
        fi
    done <<EOF
$due
EOF
    echo "    $UPD_PLUG_CURRENT current, $n_updated updated, $n_behind still behind, $n_failed failed, $UPD_PLUG_DEFERRED deferred (TTL)"
    _ext_save
    if [ -n "$failed" ]; then
        echo "    warn: failed to update:$failed — run \`claude plugin update <spec>\` yourself." >&2
    fi
    return 0
}

_remove_cache_extras() {
    local tree="$1" cache="$2" line rel
    while IFS= read -r line; do
        case "$line" in "X "?*) rel="${line#X }" ;; *) continue ;; esac
        case "/$rel/" in //*|*/../*) continue ;; esac
        [ -f "$cache/$rel" ] && [ ! -L "$cache/$rel" ] && [ ! -e "$tree/$rel" ] || continue
        rm -f -- "$cache/$rel" || echo "    could not remove $cache/$rel" >&2
    done <<<"$3"
}

_plugin_registry_version() {
    jq -r --arg k "$2" --arg s "$3" --arg p "${4:-}" \
        '[.plugins[$k][]? | select(.scope == $s and ($s == "user" or .projectPath == $p)) | .version][0] // ""' "$1" 2>/dev/null || true
}

_update_behind_plugin() {
    local mode="$1" claude_bin="$2" installed="$3" spec="$4" have="$5" want="$6" scope="$7" dir="${8:-}"
    local where="$scope scope${dir:+ at $dir}" rc=0 now
    if [ "$mode" = "check" ]; then
        echo "    would update $spec ($where: $have -> $want)"
        return 0
    fi
    echo "    ==> claude plugin update $spec --scope $scope ($where: $have -> $want)"
    if [ -n "$dir" ]; then
        (cd "$dir" && "$claude_bin" plugin update "$spec" --scope "$scope" </dev/null) || rc=1
    else
        "$claude_bin" plugin update "$spec" --scope "$scope" </dev/null || rc=1
    fi
    if [ "$rc" -ne 0 ]; then
        echo "    ERROR: update of $spec ($where) failed — run \`claude plugin update $spec --scope $scope\`${dir:+ from $dir} yourself." >&2
        chain_rc=1
        return 0
    fi
    now="$(_plugin_registry_version "$installed" "$spec" "$scope" "$dir")"
    if [ "$now" != "$want" ] && [ "$(_node_vs_pin "$now" "$want")" != ahead ]; then
        echo "    ERROR: $spec ($where) is still at '${now:-?}', not $want — the marketplace clone may be older; run: claude plugin marketplace update himmel, then re-run this step" >&2
        chain_rc=1
    fi
    return 0
}

_is_linked_worktree() {
    local g
    [ -f "$1/.git" ] || return 1
    g="$(sed -n 's/^gitdir: //p' "$1/.git" 2>/dev/null | head -n 1)"
    case "$g" in /*) ;; *) g="$1/$g" ;; esac
    [ -f "$g/gitdir" ]
}

_prune_dead_project_entries() {
    local mode="$1" installed="$2" helper="$ROOT/scripts/setup/dedupe-plugin-installs.sh" list tries=0 rc=1 line p kind
    if [ ! -f "$helper" ]; then
        echo "    warn: $helper not found; dead project entries were not pruned." >&2
        return 0
    fi
    list="$(mktemp -t himmel-prune-list.XXXXXX)" || return 0
    set -- --prune-worktrees --marketplace himmel --list-file "$list"
    [ "$mode" = "check" ] || set -- "$@" --apply
    while [ "$tries" -lt 2 ] && [ "$rc" -eq 1 ]; do
        tries=$((tries + 1))
        rc=0
        HIMMEL_INSTALLED_PLUGINS_JSON="$installed" bash "$helper" "$@" >/dev/null 2>&1 || rc=$?
        [ "$mode" != "check" ] || break
    done
    if [ "$rc" -ne 0 ]; then
        rm -f "$list"
        [ "$mode" = "check" ] && return 0
        echo "    ERROR: could not prune dead project entries from $installed" >&2
        chain_rc=1
        return 0
    fi
    while IFS="$(printf '\t')" read -r _ _ p kind; do
        [ -n "$p" ] || continue
        printf '%s\t%s\n' "$kind" "$p"
    done < "$list" | sort -u | while IFS="$(printf '\t')" read -r kind p; do
        if [ "$kind" = linked-worktree ]; then line="entries for linked worktree $p"; else line="entries for missing path $p"; fi
        if [ "$mode" = "check" ]; then echo "    would prune @himmel plugin $line"; else echo "    prune @himmel plugin $line"; fi
    done
    rm -f "$list"
    return 0
}

plugin_prune() {
    local mode="${1:-apply}"
    local installed="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
    [ -f "$installed" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    _prune_dead_project_entries "$mode" "$installed"
}

_project_enables() {
    local f v
    [ "$3" != project ] || jq -e --arg k "$2" '.enabledPlugins[$k] == true' "$1/.claude/settings.json" >/dev/null 2>&1 || return 1
    for f in "$1/.claude/settings.local.json" "$1/.claude/settings.json"; do
        [ -f "$f" ] || continue
        v="$(jq -r --arg k "$2" '(.enabledPlugins // {}) | if has($k) then .[$k] == true else "unset" end' "$f" 2>/dev/null)" || return 1
        case "$v" in
            unset) ;;
            true) return 0 ;;
            *) return 1 ;;
        esac
    done
    return 1
}

_reinstall_project_copy() {
    local mode="$1" bin="$2" spec="$3" scope="$4" ppath="$5" tree="$6" path="$7" after failed=0
    if [ "$mode" = "check" ]; then
        echo "    would reinstall $spec ($scope scope, $ppath: cache differs)"
        return 0
    fi
    echo "    ==> reinstall $spec ($scope scope, $ppath: cache differs from the checkout)"
    if ! (cd "$ppath" && "$bin" plugin uninstall --keep-data "$spec" --scope "$scope" </dev/null); then
        echo "    ERROR: uninstall of $spec in $ppath failed; it stays installed with the stale cache." >&2
        chain_rc=1
        return 0
    fi
    if ! (cd "$ppath" && "$bin" plugin install "$spec" --scope "$scope" </dev/null); then
        echo "    ERROR: $spec was uninstalled but the reinstall failed — run in $ppath: claude plugin install $spec --scope $scope" >&2
        chain_rc=1
        return 0
    fi
    if after="$(plugin_cache_drift "$tree" "$path")"; then
        _remove_cache_extras "$tree" "$path" "$after"
        after="$(plugin_cache_drift "$tree" "$path")" || failed=1
    else
        failed=1
    fi
    if [ "$failed" -eq 1 ] || [ -n "$after" ]; then
        echo "    ERROR: $spec in $ppath still differs from the checkout after the reinstall" >&2
        chain_rc=1
    fi
    return 0
}

refresh_drifted_plugin_caches() {
    local mode="${1:-apply}"
    local claude_bin="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
    local settings="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"
    local manifest="$ROOT/marketplace/.claude-plugin/marketplace.json"
    local installed="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
    echo "==> @himmel plugin version + cache refresh"
    if ! command -v "$claude_bin" >/dev/null 2>&1; then
        echo "    skip: claude CLI not on PATH."
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "    skip: jq not on PATH (cannot enumerate installed plugins)."
        return 0
    fi
    if [ ! -f "$manifest" ] || [ ! -f "$installed" ]; then
        echo "    skip: marketplace manifest or installed-plugins state not found."
        return 0
    fi
    if [ ! -f "$ROOT/scripts/lib/plugin-cache-drift.sh" ]; then
        echo "    ERROR: scripts/lib/plugin-cache-drift.sh is missing; same-version caches were not checked" >&2
        chain_rc=1
        return 0
    fi
    # shellcheck source=lib/plugin-cache-drift.sh
    # shellcheck disable=SC1091
    . "$ROOT/scripts/lib/plugin-cache-drift.sh"
    local name src row have path want tree drift failed after n=0
    _prune_dead_project_entries "$mode" "$installed"
    while IFS=' ' read -r name src; do
        [ -n "$name" ] || continue
        row="$(jq -r --arg k "$name@himmel" '[.plugins[$k][]? | select(.scope == "user")][0] | "\(.version // "") \(.installPath // "")"' "$installed" 2>/dev/null)" || row=""
        have="${row%% *}"; path="${row#* }"
        [ -n "$have" ] || continue
        want="$(jq -r '.version // empty' "$ROOT/marketplace/$src/.claude-plugin/plugin.json" 2>/dev/null)" || want=""
        [ -n "$want" ] || continue
        if [ "$want" != "$have" ]; then
            if [ "$(_node_vs_pin "$have" "$want")" != ahead ]; then
                n=$((n + 1))
                _update_behind_plugin "$mode" "$claude_bin" "$installed" "$name@himmel" "$have" "$want" user
            fi
            continue
        fi
        [ -f "$settings" ] || continue
        jq -e --arg k "$name@himmel" '.enabledPlugins[$k] == true' "$settings" >/dev/null 2>&1 || continue
        [ -n "$path" ] && [ -d "$path" ] || continue
        tree="$ROOT/marketplace/$src"
        failed=0
        drift="$(plugin_cache_drift "$tree" "$path")" || failed=1
        [ "$failed" -eq 1 ] || [ -n "$drift" ] || continue
        n=$((n + 1))
        if [ "$mode" = "check" ]; then
            if [ "$failed" -eq 1 ]; then
                echo "    would reinstall $name@himmel (compare failed)"
            else
                echo "    would reinstall $name@himmel (cache differs: $(printf '%s\n' "$drift" | cut -c3- | tr '\n' ' '))"
            fi
            continue
        fi
        if [ "$failed" -eq 1 ]; then
            echo "    compare failed for $name@himmel; reinstalling"
        else
            echo "    ==> reinstall $name@himmel (cache differs from the checkout at $have)"
        fi
        if ! "$claude_bin" plugin uninstall --keep-data "$name@himmel" </dev/null; then
            echo "    ERROR: uninstall of $name@himmel failed; it stays installed with the stale cache." >&2
            chain_rc=1
            continue
        fi
        if ! "$claude_bin" plugin install "$name@himmel" </dev/null; then
            echo "    ERROR: $name@himmel was uninstalled but the reinstall failed — run: claude plugin install $name@himmel" >&2
            chain_rc=1
            continue
        fi
        failed=0
        if after="$(plugin_cache_drift "$tree" "$path")"; then
            _remove_cache_extras "$tree" "$path" "$after"
            after="$(plugin_cache_drift "$tree" "$path")" || failed=1
        else
            failed=1
        fi
        if [ "$failed" -eq 1 ] || [ -n "$after" ]; then
            echo "    ERROR: $name@himmel still differs from the checkout after the reinstall (the marketplace clone may be older) — run: claude plugin marketplace update himmel, then re-run this step" >&2
            chain_rc=1
        fi
    done <<EOF
$(jq -r '.plugins[]? | select(.source | type == "string") | "\(.name) \(.source)"' "$manifest" 2>/dev/null)
EOF
    local scope ppath prow has_user wt_skipped=0
    while IFS=' ' read -r name src; do
        [ -n "$name" ] || continue
        want="$(jq -r '.version // empty' "$ROOT/marketplace/$src/.claude-plugin/plugin.json" 2>/dev/null)" || want=""
        [ -n "$want" ] || continue
        prow="$(jq -r --arg k "$name@himmel" '.plugins[$k][]? | select(.scope != "user") | "\(.version // "")|\(.scope)|\(.installPath // "")|\(.projectPath // "")"' "$installed" 2>/dev/null)" || prow=""
        has_user=0
        jq -e --arg k "$name@himmel" '[.plugins[$k][]? | select(.scope == "user")] | length > 0' "$installed" >/dev/null 2>&1 && has_user=1
        while IFS='|' read -r have scope path ppath; do
            [ -n "$have" ] || continue
            case "$ppath" in /*) [ -d "$ppath" ] || continue ;; *) continue ;; esac
            if [ "$have" = "$want" ]; then
                [ "$has_user" -eq 0 ] || continue
                _project_enables "$ppath" "$name@himmel" "$scope" || continue
                [ -n "$path" ] || continue
                tree="$ROOT/marketplace/$src"
                failed=0
                drift="$(plugin_cache_drift "$tree" "$path")" || failed=1
                [ "$failed" -eq 1 ] || [ -n "$drift" ] || continue
                n=$((n + 1))
                _reinstall_project_copy "$mode" "$claude_bin" "$name@himmel" "$scope" "$ppath" "$tree" "$path"
                continue
            fi
            [ "$(_node_vs_pin "$have" "$want")" != ahead ] || continue
            if [ "$has_user" -eq 1 ] && _is_linked_worktree "$ppath"; then wt_skipped=$((wt_skipped + 1)); continue; fi
            n=$((n + 1))
            _update_behind_plugin "$mode" "$claude_bin" "$installed" "$name@himmel" "$have" "$want" "$scope" "$ppath"
        done <<EOF
$prow
EOF
    done <<EOF
$(jq -r '.plugins[]? | select(.source | type == "string") | "\(.name) \(.source)"' "$manifest" 2>/dev/null)
EOF
    [ "$wt_skipped" -eq 0 ] || echo "    skipped $wt_skipped behind project entr$([ "$wt_skipped" -eq 1 ] && echo y || echo ies) of linked worktrees (a user-scope install covers them); prune them: bash scripts/setup/dedupe-plugin-installs.sh --prune-worktrees --apply"
    [ "$n" -gt 0 ] || [ "$wt_skipped" -gt 0 ] || echo "    every @himmel plugin is current and its cache matches the checkout."
    return 0
}

_node_vs_pin() {
    local have="${1#v}" pin="${2#v}"
    case "$pin"  in ''|*[!0-9.]*|.*|*.|*..*|*.*.*.*) echo unknown; return 0 ;; esac
    case "$have" in ''|*[!0-9.]*|.*|*.|*..*)          echo unknown; return 0 ;; esac
    local p_rest="$pin" h_rest="$have" p h
    while [ -n "$p_rest" ]; do
        p="${p_rest%%.*}"
        if [ "$p_rest" = "$p" ]; then p_rest=""; else p_rest="${p_rest#*.}"; fi
        h="${h_rest%%.*}"
        if [ "$h_rest" = "$h" ]; then h_rest=""; else h_rest="${h_rest#*.}"; fi
        [ -n "$h" ] || h=0
        if [ $((10#$h)) -lt $((10#$p)) ]; then echo behind; return 0; fi
        if [ $((10#$h)) -gt $((10#$p)) ]; then echo ahead; return 0; fi
    done
    echo match
}

_tool_pin() {
    local var
    case "$1" in
        bun)  [ ! -f "$ROOT/.bun-version" ] || tr -d '[:space:]' < "$ROOT/.bun-version"; return 0 ;;
        node) var=NODE_VERSION ;;
        uv)   var=UV_VERSION ;;
        rtk)  var=RTK_VERSION ;;
        *)    return 0 ;;
    esac
    local pins="$ROOT/scripts/machine-setup/installer-pins.sh"
    [ ! -f "$pins" ] || sed -n "s/^$var=\"\([0-9][0-9.]*\)\".*/\1/p" "$pins" | head -1
}

_pin_left() { echo "left:$1"; }

_pin_method() {
    local tool="$1" found real owner pkg="" nvm_dir
    found="$(command -v "$tool")"
    real="$(_cli_realpath "$found" 2>/dev/null || echo "$found")"
    owner="$(_cli_owner "$real")"
    case "$owner" in
        pacman) _pin_left "pacman owns it"; return 0 ;;
        npm)    _pin_left "npm owns it"; return 0 ;;
        brew)
            case "$real" in */Cellar/*) pkg="${real#*/Cellar/}"; pkg="${pkg%%/*}" ;; esac
            case "$pkg" in
                ''|*@*) _pin_left "Homebrew installed it under a versioned or unknown name" ;;
                *)
                    if [ -O "${real%%/Cellar/*}/Cellar" ]; then echo "brew:$pkg"
                    else _pin_left "another user's Homebrew owns it"; fi ;;
            esac
            return 0 ;;
    esac
    if [ "$tool" = node ]; then
        nvm_dir="$(_cli_realpath "${NVM_DIR:-$HOME/.nvm}" 2>/dev/null || true)"
        case "$real" in
            "$(_cli_realpath "$HOME")"/*) ;;
            *) _pin_left "it is not installed under your home folder"; return 0 ;;
        esac
        if [ -n "$nvm_dir" ] && [ -s "$nvm_dir/nvm.sh" ]; then
            case "$real" in "$nvm_dir"/versions/node/v*/bin/node) echo nvm; return 0 ;; esac
        fi
        case "$real" in */node-versions/v*/installation/bin/node) echo fnm; return 0 ;; esac
    else
        local own=""
        case "$tool" in
            bun) own="$HOME/.bun/bin/bun" ;;
            uv|rtk) own="$HOME/.local/bin/$tool" ;;
        esac
        if [ "$found" = "$own" ] && [ -f "$own" ] && [ ! -L "$own" ] && [ -O "$own" ] && [ -w "$(dirname "$own")" ]; then
            echo "$tool-own"; return 0
        fi
    fi
    _pin_left "Himmel does not recognise how it was installed"
}

_pin_run() {
    # shellcheck source=lib/timeout-bin.sh
    # shellcheck disable=SC1090,SC1091
    [ -n "${_TIMEOUT_BIN:-}" ] || [ ! -f "$ROOT/scripts/lib/timeout-bin.sh" ] || . "$ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null
    if [ -n "${_TIMEOUT_BIN:-}" ]; then "$_TIMEOUT_BIN" -k 10 900 "$@"; else "$@"; fi
}

_pin_platform() {
    local os arch
    case "$(uname -s 2>/dev/null)" in Darwin) os=darwin ;; Linux) os=linux ;; *) return 1 ;; esac
    case "$(uname -m 2>/dev/null)" in x86_64|amd64) arch=x64 ;; arm64|aarch64) arch=aarch64 ;; *) return 1 ;; esac
    echo "$os-$arch"
}

_pin_replace_binary() (
    tool="$1" want="$2" dest="$HOME/.local/bin/$1"
    [ "$tool" != bun ] || dest="$HOME/.bun/bin/bun"
    # shellcheck source=machine-setup/installer-pins.sh
    # shellcheck disable=SC1090,SC1091
    . "$ROOT/scripts/machine-setup/installer-pins.sh" || exit 1
    # shellcheck source=lib/prim.sh
    # shellcheck disable=SC1090,SC1091
    . "$ROOT/scripts/lib/prim.sh" || exit 1
    plat="$(_pin_platform)" || { echo "no release for this system"; exit 1; }
    tmp="$(TMPDIR="${dest%/*}" tmpdir)" || exit 1
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    case "$tool" in
        bun)
            asset="bun-$plat"
            if [ "$plat" = linux-x64 ] && ! grep -qw avx2 /proc/cpuinfo 2>/dev/null; then asset="$asset-baseline"; fi
            base="https://github.com/oven-sh/bun/releases/download/bun-v$want"
            asset_file="$asset.zip" sums=SHASUMS256.txt ;;
        rtk)
            case "$plat" in
                linux-x64)      asset=x86_64-unknown-linux-musl ;;
                linux-aarch64)  asset=aarch64-unknown-linux-gnu ;;
                darwin-x64)     asset=x86_64-apple-darwin ;;
                *)              asset=aarch64-apple-darwin ;;
            esac
            base="https://github.com/rtk-ai/rtk/releases/download/v$want"
            asset_file="rtk-$asset.tar.gz" sums=checksums.txt ;;
        uv)
            case "$plat" in
                linux-x64)      asset=x86_64-unknown-linux-gnu ;;
                linux-aarch64)  asset=aarch64-unknown-linux-gnu ;;
                darwin-x64)     asset=x86_64-apple-darwin ;;
                *)              asset=aarch64-apple-darwin ;;
            esac
            asset="uv-$asset"
            base="https://github.com/astral-sh/uv/releases/download/$want"
            asset_file="$asset.tar.gz" sums="$asset.tar.gz.sha256" ;;
    esac
    sha=""
    if [ "$tool" = bun ] && [ "$asset" = bun-linux-x64 ]; then sha="$(bun_sha256 "$want" 2>/dev/null)" || sha=""; fi
    if [ -z "$sha" ]; then
        curl -fsSL --proto '=https' --proto-redir '=https' --max-time 120 -o "$tmp/sums" "$base/$sums" \
            || { echo "the checksum list could not be downloaded"; exit 1; }
        sha="$(awk -v f="$asset_file" '$2 == f || $2 == "*" f { print $1 }' "$tmp/sums")"
        [ -n "$sha" ] || { echo "the release lists no checksum for $asset_file"; exit 1; }
    fi
    pin_fetch "$base/$asset_file" "$sha" "$tmp/asset" 2>&1 || exit 1
    case "$tool" in
        bun)
            python3 -I -m zipfile -e "$tmp/asset" "$tmp/x" || { echo "the archive could not be unpacked"; exit 1; }
            new="$tmp/x/$asset/bun" ;;
        rtk)
            tar -xzf "$tmp/asset" -C "$tmp" || { echo "the archive could not be unpacked"; exit 1; }
            new="$tmp/rtk" ;;
        uv)
            tar -xzf "$tmp/asset" -C "$tmp" || { echo "the archive could not be unpacked"; exit 1; }
            new="$tmp/$asset/uv" ;;
    esac
    chmod 755 "$new" || exit 1
    got="$(_cli_bare_version "$("$new" --version 2>/dev/null || true)")"
    [ "$got" = "$want" ] || { echo "the downloaded program does not report $want here"; exit 1; }
    if [ "$tool" = uv ]; then
        atomic_write "${dest}x" < "$tmp/$asset/uvx" || { echo "the new uvx could not be put in place"; exit 1; }
        chmod 755 "${dest}x" || exit 1
    fi
    mv -f "$new" "$dest" || { echo "the new program could not be put in place"; exit 1; }
)

_pin_nvm() {
    # shellcheck disable=SC2016
    _pin_run bash -c '
        . "$1/nvm.sh" --no-use || exit 1
        nvm install "$2" --reinstall-packages-from="$3" && nvm alias default "$2"
    ' _ "${NVM_DIR:-$HOME/.nvm}" "$1" "$2" </dev/null
}

_pin_nvm_default() {
    bash -c '. "$1/nvm.sh" --no-use && nvm version default' _ "${NVM_DIR:-$HOME/.nvm}" </dev/null 2>/dev/null
}

_pin_blocked() {
    local tool="$1" want="$2" method="$3" current default offered others pkg
    case "$method" in
        nvm)
            default="$(_pin_nvm_default)"
            current="$(_cli_realpath "$(command -v node)")"; current="${current%/bin/node}"; current="${current##*/}"
            if [ "$default" = "v$want" ]; then echo 'done'
            elif [ "$default" != "$current" ]; then echo "your nvm default is $default, not the $current in use"; fi ;;
        fnm)
            default="$(fnm default 2>/dev/null)"
            current="$(_cli_realpath "$(command -v node)")"; current="${current%/installation/bin/node}"
            others=""
            for pkg in "$current"/installation/lib/node_modules/*; do
                case "${pkg##*/}" in npm|corepack|'*') ;; *) others="$others${others:+ }${pkg##*/}" ;; esac
            done
            current="${current##*/}"
            if [ "$default" = "v$want" ]; then echo 'done'
            elif [ "$default" != "$current" ]; then echo "your fnm default is $default, not the $current in use"
            elif [ -n "$others" ]; then echo "its global packages ($others) would not move to a new fnm version"; fi ;;
        brew:*)
            offered="$(brew info --json=v2 "${method#brew:}" 2>/dev/null | jq -r '.formulae[0].versions.stable // empty' 2>/dev/null)"
            [ "$offered" = "$want" ] || echo "Homebrew offers ${offered:-nothing readable}, not the pinned $want" ;;
    esac
}

_pin_apply() {
    local tool="$1" want="$2" method="$3" current after out prefix
    case "$method" in
        bun-own|uv-own|rtk-own)
            out="$(_pin_replace_binary "$tool" "$want" 2>&1)" || { _last_line_trimmed "$out"; return 1; }
            after="$("$HOME/$([ "$tool" = bun ] && echo .bun || echo .local)/bin/$tool" --version 2>/dev/null)" ;;
        nvm)
            current="$(_cli_realpath "$(command -v node)")"; current="${current%/bin/node}"; current="${current##*/}"
            out="$(_pin_nvm "$want" "$current" 2>&1)" || { _last_line_trimmed "$out"; return 1; }
            after="$("${NVM_DIR:-$HOME/.nvm}/versions/node/v$want/bin/node" --version 2>/dev/null)" ;;
        fnm)
            out="$({ _pin_run fnm install "$want" && fnm default "$want"; } 2>&1 </dev/null)" || { _last_line_trimmed "$out"; return 1; }
            after="$(fnm default 2>/dev/null)" ;;
        brew:*)
            out="$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 \
                _pin_run brew upgrade "${method#brew:}" 2>&1 </dev/null)" || { _last_line_trimmed "$out"; return 1; }
            prefix="$(brew --prefix 2>/dev/null)"
            after="$("$prefix/opt/${method#brew:}/bin/$tool" --version 2>/dev/null)" ;;
    esac
    [ "$(_cli_bare_version "$after")" = "$want" ] || { echo "it still does not report $want afterwards"; return 1; }
}

_report_behind_pin() {
    local tool="$1" mode="$2" want have method why="" state detail
    command -v "$tool" >/dev/null 2>&1 || return 0
    want="$(_tool_pin "$tool")"
    [ -n "$want" ] || return 0
    have="$(_cli_bare_version "$("$tool" --version 2>/dev/null || true)")"
    [ "$(_node_vs_pin "$have" "$want")" = behind ] || return 0
    local failed_before=""
    case $'\n'"$PROBE_TOOL_ROWS" in *$'\n'"$tool|failed|"*) failed_before=1 ;; esac
    if [ "$mode" = "apply" ] && [ "$tool" = rtk ] && ! _vm_proof_gate toolchain; then mode=held; fi

    method="$(_pin_method "$tool")"
    case "$method" in
        left:*) why="${method#left:}" ;;
        brew:*)
            [ "$mode" != "apply" ] || brew update --quiet >/dev/null 2>&1 </dev/null || true
            why="$(_pin_blocked "$tool" "$want" "$method")" ;;
        *)  why="$(_pin_blocked "$tool" "$want" "$method")" ;;
    esac

    [ "$mode" != "held" ] || why="held by the VM-first gate (vm.mode=none or an unreadable setting)"

    if [ "$why" = 'done' ]; then
        echo "    $tool $want is already installed; new terminals use it, this one still has $have."
        state=up-to-date detail="$want"
    elif [ -n "$why" ]; then
        echo "    $tool $have is behind its pin $want and is left alone: $why."
        state=skipped detail="have $have, wanted $want — left alone: $why"
    elif [ "$mode" != "apply" ]; then
        echo "    $tool $have is behind its pin $want; an update would bring it to $want."
        return 0
    elif why="$(_pin_apply "$tool" "$want" "$method")"; then
        echo "    $tool was updated from $have to $want."
        state=updated detail="$have -> $want"
    else
        echo "    $tool could not be updated to $want, so $have stays: $why"
        state=failed detail="$have stays — $why"
    fi
    [ "$mode" != "check" ] || return 0
    [ -z "$failed_before" ] || [ "$state" = updated ] || [ "$state" = failed ] || return 0
    PROBE_TOOL_ROWS="$(printf '%s' "$PROBE_TOOL_ROWS" | grep -v "^$tool|" || true)"
    [ -z "$PROBE_TOOL_ROWS" ] || PROBE_TOOL_ROWS="$PROBE_TOOL_ROWS"$'\n'
    _probe_tool_row "$tool" "$state" "$detail"
}

report_toolchain() {
    local mode="$1"
    echo ""
    echo "==> node/npm/bun toolchain"
    warn_bun_versions
    if [ "$mode" = "apply" ] && ! _vm_proof_gate toolchain; then
        _probe_tool_row bun skipped "HELD by the VM-first gate"
        mode=held
    fi

    local nvmrc="$ROOT/.nvmrc"
    if [ ! -f "$nvmrc" ]; then
        echo "    skip: .nvmrc not found."
        _ver_row node - - n/a ".nvmrc not found"
        return 0
    fi
    local pin
    pin="$(tr -d '[:space:]' < "$nvmrc")"

    if command -v node >/dev/null 2>&1; then
        local node_ver verdict
        node_ver="$(node --version 2>/dev/null)"
        verdict="$(_node_vs_pin "$node_ver" "$pin")"
        case "$verdict" in
            behind)  _ver_row node "$node_ver" ".nvmrc $pin" behind ;;
            unknown) _ver_row node "$node_ver" ".nvmrc $pin" unknown "one of them is not a plain version number" ;;
            ahead)   _ver_row node "$node_ver" ".nvmrc $pin" current "ahead of the pin" ;;
            *)       _ver_row node "$node_ver" ".nvmrc $pin" current ;;
        esac
        if [ "$verdict" = "unknown" ]; then
            echo "    node $node_ver vs .nvmrc pin ($pin) — one of them is not a plain version number; cannot compare (report only)."
        elif [ "$verdict" = "ahead" ]; then
            echo "    node $node_ver is ahead of pin (.nvmrc $pin) — report only; the pin was not moved."
        elif [ "$verdict" = "behind" ]; then
            echo "    node $node_ver is behind pin (.nvmrc $pin) — NOT moving it automatically."
        else
            echo "    node $node_ver matches the .nvmrc pin ($pin)."
        fi
    else
        echo "    node: not on PATH."
        _ver_row node - ".nvmrc $pin" n/a "not on PATH"
    fi

    if command -v npm >/dev/null 2>&1; then
        echo "    npm $(npm --version 2>/dev/null) ships with node — report only; it moves when the pinned node does."
    else
        echo "    npm: not on PATH."
    fi

    if command -v bun >/dev/null 2>&1; then
        local bun_ver bun_pin
        bun_ver="$(bun --version 2>/dev/null)"
        bun_pin="$(_tool_pin bun)"
        local bun_verdict=match
        [ -z "$bun_pin" ] || bun_verdict="$(_node_vs_pin "$bun_ver" "$bun_pin")"
        case "$bun_verdict" in
            match|ahead)
                echo "    bun $bun_ver is not behind the .bun-version pin${bun_pin:+ $bun_pin} — report only."
                local bun_note="$bun_ver"
                [ "$bun_verdict" != ahead ] || bun_note="$bun_ver, newer than the .bun-version pin $bun_pin"
                if [ "$mode" != "held" ]; then _probe_tool_row bun up-to-date "$bun_note"; fi ;;
            unknown)
                echo "    bun '$bun_ver' cannot be compared with the .bun-version pin $bun_pin — report only."
                if [ "$mode" != "held" ]; then _probe_tool_row bun skipped "version unreadable, pin $bun_pin"; fi ;;
        esac
    else
        echo "    bun: not on PATH — the qmd fork update and the jira CLI's bun fallback are both disabled (see above)."
    fi

    local t
    for t in node uv bun; do _report_behind_pin "$t" "$mode"; done
    return 0
}

_channel_origin_tag_names() {
    local out sha ref
    out=$(git ls-remote --tags origin 'v*' 2>/dev/null) || return 1
    [ -z "$out" ] && return 0
    while IFS="$(printf '\t')" read -r sha ref; do
        [ -z "$ref" ] && continue
        case "$ref" in
            *'^{}') continue ;;
        esac
        echo "${ref#refs/tags/}"
    done <<EOF
$out
EOF
}

_channel_origin_tag_commit() {
    local want="$1" out sha ref direct="" peeled=""
    out=$(git ls-remote --tags origin "refs/tags/$want" "refs/tags/$want^{}" 2>/dev/null) || return 1
    while IFS="$(printf '\t')" read -r sha ref; do
        case "$ref" in
            "refs/tags/$want") direct="$sha" ;;
            "refs/tags/$want"'^{}') peeled="$sha" ;;
        esac
    done <<EOF
$out
EOF
    if [ -n "$peeled" ]; then
        echo "$peeled"
    elif [ -n "$direct" ]; then
        echo "$direct"
    else
        return 1
    fi
}

_channel_resolve_tag() {
    local names
    names=$(_channel_origin_tag_names) || return 2
    _channel_best_tag "$1" "$names"
}

_channel_follow() {
    local channel="$1" mode="$2" tag describe tag_commit head_commit before

    if ! git fetch --tags origin 2>/dev/null; then
        if [ "$mode" = "check" ]; then
            echo "update --check: could not reach origin for tags (offline or no remote configured)."
            STATUS_pull="skipped"; DETAIL_pull="could not fetch tags from origin"
            _ver_row himmel "$(_ver_describe)" - unknown "could not fetch tags from origin"
            return 0
        fi
        STATUS_pull="failed"
        DETAIL_pull="could not fetch tags from origin (offline or no remote configured) — resolve manually, then re-run"
        return 1
    fi

    local resolve_rc=0
    tag=$(_channel_resolve_tag "$channel") || resolve_rc=$?
    if [ "$resolve_rc" -eq 2 ]; then
        STATUS_pull="failed"
        DETAIL_pull="could not query origin for $channel release tags — resolve manually, then re-run"
        echo "update: could not query origin for $channel release tags (network or auth failure) — resolve manually, then re-run" >&2
        _ver_row himmel "$(_ver_describe)" - unknown "could not query origin for $channel release tags"
        return 1
    fi
    if [ "$resolve_rc" -ne 0 ]; then
        local msg
        if [ "$channel" = "stable" ]; then
            msg="no stable release yet — nothing to follow"
        else
            msg="no pre release yet — nothing to follow"
        fi
        echo "$msg"
        STATUS_pull="skipped"; DETAIL_pull="$msg"
        _ver_row himmel "$(_ver_describe)" - n/a "$msg"
        return 0
    fi

    describe=$(git describe --tags --always 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo "?")
    tag_commit=$(_channel_origin_tag_commit "$tag" || echo "")
    head_commit=$(git rev-parse HEAD 2>/dev/null || echo "")
    if [ -z "$tag_commit" ] || [ -z "$head_commit" ]; then
        STATUS_pull="failed"
        DETAIL_pull="could not resolve $tag or HEAD to a commit — resolve manually, then re-run"
        return 1
    fi

    if [ "$tag_commit" = "$head_commit" ]; then
        echo "status:   up to date — at $channel $tag."
        STATUS_pull="up-to-date"; DETAIL_pull="already at $tag ($channel)"
        _ver_row himmel "$(_ver_describe)" "$tag" current "$channel channel"
        return 0
    fi

    if git merge-base --is-ancestor "$tag_commit" "$head_commit" 2>/dev/null; then
        echo "status:   not behind — leaving as-is (HEAD ahead of $channel $tag, at $describe)."
        STATUS_pull="up-to-date"; DETAIL_pull="not behind — leaving as-is (HEAD ahead of $tag)"
        _ver_row himmel "$(_ver_describe)" "$tag" current "$channel channel; HEAD ahead of the tag"
        return 0
    fi

    if git merge-base --is-ancestor "$head_commit" "$tag_commit" 2>/dev/null; then
        if [ "$mode" = "check" ]; then
            echo "behind $channel $tag (at $describe)"
            STATUS_pull="skipped"; DETAIL_pull="behind $channel $tag (at $describe) — run without --check to switch"
            _ver_row himmel "$(_ver_describe)" "$tag" behind "$channel channel"
            return 0
        fi
        if is_dirty_tracked "$ROOT"; then
            STATUS_pull="failed"
            DETAIL_pull="checkout has uncommitted changes — refusing to switch onto $tag with a dirty tree; commit or stash your changes, then re-run"
            return 1
        fi
        before="$describe"
        local was sync_rc=0
        was=$(git symbolic-ref --quiet --short HEAD 2>/dev/null) || was=""
        if ! git switch --detach >/dev/null 2>&1; then
            [ -z "$was" ] || git switch -q "$was"
            STATUS_pull="failed"
            DETAIL_pull="git switch --detach failed — resolve manually, then re-run"
            return 1
        fi
        _sync_locked_runtime "$tag_commit" "" || sync_rc=$?
        if [ "$sync_rc" -ne 0 ] && [ "$sync_rc" -ne 10 ]; then
            [ -z "$was" ] || git switch -q "$was"
            STATUS_pull="failed"
            DETAIL_pull="update to $tag with a locked runtime failed — see the output above, then re-run"
            return 1
        fi
        if [ "$sync_rc" -eq 10 ] && ! git switch --detach "$tag_commit" >/dev/null 2>&1; then
            [ -z "$was" ] || git switch -q "$was"
            STATUS_pull="failed"
            DETAIL_pull="git switch --detach $tag failed — resolve manually, then re-run"
            return 1
        fi
        STATUS_pull="updated"; DETAIL_pull="${before:-?} -> $tag (channel=$channel, detached)"
        return 0
    fi

    STATUS_pull="failed"
    DETAIL_pull="cannot compare HEAD ($describe) to $channel $tag — histories diverged; resolve manually, then re-run"
    return 1
}

_rs_state_dir() { printf '%s' "$HOME/.himmel/state"; }

_rs_source_stamp() {
    local listing
    case "$1" in
        jira_cli) listing=$(git -C "$ROOT" ls-tree HEAD -- scripts/jira/src scripts/jira/package.json scripts/jira/package-lock.json scripts/jira/tsconfig.json 2>/dev/null) || return 1
              [ -n "$listing" ] || return 1
              printf '%s\n' "$listing" | git -C "$ROOT" hash-object --stdin ;;
        marketplace) git -C "$ROOT" rev-parse "HEAD:marketplace" 2>/dev/null ;;
    esac
}

_rs_paths() {
    case "$1" in
        jira_cli) echo "scripts/jira/src scripts/jira/package.json scripts/jira/package-lock.json scripts/jira/tsconfig.json" ;;
        marketplace) echo "marketplace" ;;
        config_ui) echo "scripts/config-ui" ;;
        bypass_daemon) echo "scripts/station-ops scripts/himmelctl/lib/bypass-flags.json scripts/hooks/t3-maintainer-lib.sh" ;; # t13b-ok: names the bypass daemon's source paths for the dirty check, starts nothing
    esac
}

_rs_dirty() {
    local out
    # shellcheck disable=SC2046  # the pathspec list is a fixed literal, split on purpose
    out=$(git -C "$ROOT" status --porcelain --untracked-files=normal -- $(_rs_paths "$1") 2>/dev/null) || { echo "git status failed"; return 0; }
    printf '%s\n' "$out" | head -n 1
}

_rs_stamp_built() {
    local id="$1" pre="${2:-}" stamp
    [ -z "$(_rs_dirty "$id")" ] || return 0
    stamp=$(_rs_source_stamp "$id") || return 0
    [ "$stamp" = "$pre" ] || return 0
    mkdir -p "$(_rs_state_dir)" 2>/dev/null && printf '%s\n' "$stamp" > "$(_rs_state_dir)/$id-built-tree" 2>/dev/null || true
}

_rs_behind_stamp() {
    local id="$1" stamp built=""
    stamp=$(_rs_source_stamp "$id") || return 1
    [ ! -f "$(_rs_state_dir)/$id-built-tree" ] || built=$(cat "$(_rs_state_dir)/$id-built-tree")
    [ "$built" != "$stamp" ]
}

_rs_stale_jira_cli() {
    [ -f "$ROOT/scripts/jira/package.json" ] || return 1
    [ -f "$ROOT/scripts/jira/dist/index.js" ] || return 0
    _rs_behind_stamp jira_cli
}

_rs_stale_marketplace() {
    command -v "${HIMMEL_UPDATE_CLAUDE_BIN:-claude}" >/dev/null 2>&1 || return 1
    _rs_behind_stamp marketplace
}

_rs_stale_config_ui() {
    local web="$ROOT/scripts/config-ui/agui-web" tree built=""
    [ -f "$web/package.json" ] || return 1
    [ ! -f "$(_rs_state_dir)/config-ui-rebuild-pending" ] || return 0
    [ -d "$web/dist" ] || return 1
    tree=$(git -C "$ROOT" rev-parse HEAD:scripts/config-ui 2>/dev/null) || return 1
    [ ! -f "$(_rs_state_dir)/config-ui-built-tree" ] || built=$(cat "$(_rs_state_dir)/config-ui-built-tree")
    [ "$built" != "$tree" ]
}

_rs_stale_bypass_daemon() { # t13b-ok: function name only; it asks the existing update_bypass_daemon whether its script changed, starts nothing
    STATUS_bypass_daemon=""; DETAIL_bypass_daemon="" # t13b-ok: clears the status variables before the check, starts nothing
    update_bypass_daemon check >/dev/null 2>&1 || true # t13b-ok: runs the existing update step in check mode, which only reports and restarts nothing
    case "$DETAIL_bypass_daemon" in "check mode — would restart"*) return 0 ;; esac # t13b-ok: reads the check-mode answer to mark the component stale, starts nothing
    [ "$STATUS_bypass_daemon" != "failed" ] || RS_CHECK_FAIL="${DETAIL_bypass_daemon:-the bypass check failed}" # t13b-ok: records a failed check-mode answer for the status row, starts nothing
    return 1
}

_rs_pid_alive() { case "$1" in ''|*[!0-9]*|0|1) return 1 ;; esac; kill -0 "$1" 2>/dev/null; }
_rs_group_alive() { case "$1" in ''|*[!0-9]*|0|1) return 1 ;; esac; kill -0 -- "-$1" 2>/dev/null; }

_rs_busy() {
    local lock pid="" pgid=""
    lock="$(_rs_state_dir)/config-ui/write.lock"
    if ! HIMMEL_UPDATE_GATEWAY_WAIT_SECS=0 wait_for_review_panels; then
        RS_BUSY="$GATEWAY_HELD_FOR"
        return 0
    fi
    if [ -r "$lock" ]; then
        read -r pid _ pgid < "$lock" || true
        if _rs_pid_alive "$pid" || _rs_group_alive "$pgid"; then
            RS_BUSY="a Config UI action is running (write lock held by pid ${pid:-?})"
            return 0
        fi
    fi
    return 1
}

_rs_hold_write_lock() {
    local lock mine seen own pid="" pgid="" rc=1
    lock="$(_rs_state_dir)/config-ui/write.lock"
    mine="$lock.$$.tmp"
    mkdir -p "${lock%/*}" || return 1
    own=$(ps -o pgid= -p "$$" 2>/dev/null | tr -cd '0-9')
    [ "$own" = "$$" ] || [ "$own" = "${HIMMEL_RS_OWN_GROUP:-}" ] || own=""
    printf '%s rebuild-stale-%s %s\n' "$$" "$$" "$own" > "$mine" || return 1
    if ln "$mine" "$lock" 2>/dev/null; then
        rc=0
    elif seen=$(cat "$lock" 2>/dev/null); then
        read -r pid _ pgid <<< "$seen" || true
        if ! _rs_pid_alive "$pid" && ! _rs_group_alive "$pgid" && ln "$mine" "$lock.break" 2>/dev/null; then
            if [ "$(cat "$lock" 2>/dev/null)" = "$seen" ]; then
                rm -f "$lock"
                ! ln "$mine" "$lock" 2>/dev/null || rc=0
            fi
            rm -f "$lock.break"
        fi
    fi
    rm -f "$mine"
    return "$rc"
}

_rs_row() { printf '    %-14s %-10s %s\n' "$1" "$2" "$3"; }

_rs_step() {
    local id="$1" apply_fn="$2" dirty sv dv status detail
    RS_CHECK_FAIL=""
    if ! "_rs_stale_$id"; then
        if [ -n "$RS_CHECK_FAIL" ]; then
            _rs_row "$id" failed "$RS_CHECK_FAIL"
            RS_RC=1
            return 0
        fi
        _rs_row "$id" current "built from HEAD"
        return 0
    fi
    dirty=$(_rs_dirty "$id")
    if [ -n "$dirty" ]; then
        _rs_row "$id" deferred "uncommitted edits under $(_rs_paths "$id") ($dirty) — not built from them; commit or stash, the next run rebuilds"
        return 0
    fi
    sv="STATUS_$id"; dv="DETAIL_$id"
    "$apply_fn" apply || RS_RC=1
    status="${!sv:-}"; detail="${!dv:-}"
    _rs_row "$id" "${status:-current}" "$detail"
    [ "$status" != "failed" ] || RS_RC=1
}

rebuild_stale() {
    RS_RC=0
    echo "==> rebuild stale components (no pull, no stash, no edit to the working tree)"
    if [ ! -e "$ROOT/.git" ]; then
        echo "    nothing to do: $ROOT is not a git checkout — a release install updates through himmelctl update."
        return 0
    fi
    if [ "$(git -C "$ROOT" rev-parse --path-format=absolute --git-dir 2>/dev/null)" != "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ]; then
        echo "    skip: run from a linked worktree — the services serve the primary checkout; run it there."
        return 0
    fi
    if _rs_busy; then
        echo "    deferred: $RS_BUSY — nothing was rebuilt or restarted; the next run retries."
        return 0
    fi
    if ! _rs_hold_write_lock; then
        echo "    deferred: a Config UI action is running — nothing was rebuilt or restarted; the next run retries."
        return 0
    fi
    _rs_step config_ui update_config_ui
    _rs_step jira_cli update_jira_cli
    _rs_step bypass_daemon update_bypass_daemon # t13b-ok: calls the existing update_bypass_daemon step, which restarts the unit through the service manager only when its script changed
    _rs_step marketplace update_marketplace
    rm -f "$(_rs_state_dir)/config-ui/write.lock"
    return "$RS_RC"
}

[ "${HIMMEL_UPDATE_LIB:-}" = "1" ] && return 0

print_usage() {
    cat <<'USAGE'
Usage: scripts/himmel-update.sh [MODE]

Update the himmel checkout and every component it manages. With no MODE it runs
the real update: pull, marketplace re-sync, jira CLI rebuild, qmd fork, hermes,
luna template, then the advisory steps (codex, toolchain,
probe-mode station tools such as rtk).

Modes:
  (none)              run the real update
  --check, --dry-run  report behind/ahead + gaps; pull and change nothing
  --versions          one row per component — installed vs available, behind
                      marked; read-only. Exit 0 all current, 1 any behind,
                      3 none behind but some could not be determined
  --rebuild-stale     no pull, no stash: rebuild and restart only the components
                      whose committed HEAD moved past what they were built from
                      (config UI + himmel-ui.service, jira CLI, bypass launcher,
                      marketplace). A component with uncommitted edits is left
                      alone; a running review panel or Config UI action defers
                      the whole run. What the auto-update cadence runs.
USAGE
    printf '%s\n' '  --only <item>       run ONE step: pull marketplace jira_cli config_ui statechart bypass_daemon telegram afk_helper qmd_fork hermes cgroup_watch' # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names it in the usage text
    cat <<'USAGE'
                      luna_template graphify graph marketplaces toolchain tools
                      drift drift-check (installer-drift pass; -check is read-only)
                      plugin-refresh (update version-behind @himmel plugins in
                      user and project scopes, prune entries for deleted
                      worktrees, reinstall a same-version plugin cache that
                      differs from the checkout; exit 1 if one fails)
                      t3_providers (one T3 Code provider instance per launch
                      profile in T3's settings file; skipped without T3)
                      agy_profiles (Antigravity profile homes before that sync,
                      behind the agy_design_profile flag, default off)
                      harness_links (link shared user skills into set-up
                      harness homes)
                      tmp_reap (arm the hourly reaper of the disk temp root)
  --graphify-only     alias for --only graphify: clear a graphify pin-sync skip
                      from a slot with no live Claude session
  --plugins-check     just the plugin install-state report; no git, no network
  -h, --help          this text

Options (any position):
  --skip <name>[,<name>]
                      full update and --check only: leave these steps out
                      (the --only names, e.g. --skip hermes,env_migration,
                      and codex = the Codex setup, luna_mcp = the Luna search
                      server, which have no --only form);
                      the status table shows each as left out
  -v, -vv, -vvv, --verbose
                      print the full step-by-step output; the default shows
                      only changes, warnings, errors and the status table
  (progress)          a progress line per step on a terminal, one plain line
                      per step otherwise; long per-item output goes to the log
  --no-color          no ANSI color (also off when stdout is not a terminal or
                      NO_COLOR is set)
  --no-sudo           never run sudo; print the exact command instead (afk-sudo
                      root helper refresh)
  --refresh-external  retry every external item now (manual-tier marketplaces,
                      unversioned or project-only plugins, stale pins) instead of
                      waiting out HIMMEL_UPDATE_EXTERNAL_TTL_HOURS

Every real, --check and --only run writes its full transcript to
himmel-update-YYYYMMDD-HHMMSS.log in the logs folder under ~/.himmel (mode 0600,
copied to himmel-update-latest.log) and prints that path first, and again on failure. --only prints the
chosen step's output in full.

Environment: HIMMEL_UPDATE_CHANNEL=stable|pre follows release tags instead of the
branch upstream; HIMMEL_UPDATE_AUTOSTASH=1 autostashes a dirty tree around the pull.
HIMMEL_UPDATE_EXTERNAL_TTL_HOURS=<n> (default 24, 0 = every run) is how long an
external item waits before it is retried; its rows live in
~/.himmel/state/external-refresh.tsv.
HIMMEL_UPDATE_VM_ACK=<rollback point> is the operator ack for a VM-proof roll
(toolchain) under vm.mode=none, honoured only with --only toolchain; under a
vm.mode config error nothing rolls (docs/setup/vm-mode.md).
USAGE
}
UPD_LATEST=""
UPD_FULL=0
UPD_FIFO_DIR=""
UPD_SENTINEL=""
UPD_MARK=""
UPD_COLS=0
UPD_BAR=0
UPD_STEP=0
UPD_STEPS=0
DRIFT_PID=""
UPD_AWK_PROG=''
read -r -d '' UPD_AWK_PROG <<'AWK' || true
function ccode(c) {
    if (c == "R") return ESC "[1;31m"
    if (c == "Y") return ESC "[33m"
    if (c == "G") return ESC "[32m"
    if (c == "D") return ESC "[2m"
    if (c == "H") return ESC "[1m"
    return ""
}
function clearbar() {
    if (bar) printf "\r%s[K", ESC
}
function marked(rest,   kind, f, label, i, n, t, done, b, plain) {
    kind = substr(rest, 1, 2); rest = substr(rest, 3)
    if (kind == "d ") {
        if (logfile != "") { print redact(rest) >> logfile; fflush(logfile) }
        if (full) emit(rest, head_class(rest))
        return
    }
    split(rest, f, " ")
    n = f[1] + 0; t = f[2] + 0
    label = rest; sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", label)
    plain = "[" n "/" t "] " label " (" f[3] "s)"
    if (logfile != "") { print plain >> logfile; fflush(logfile) }
    if (!bar) { emit(plain, "D"); return }
    done = t > 0 ? int(n * 10 / t) : 0
    b = ""
    for (i = 1; i <= 10; i++) b = b (i <= done ? "#" : "-")
    clearbar()
    plain = sprintf("[%s] %s/%s %s (%ss)", b, n, t, label, f[3])
    if (cols > 1) plain = substr(plain, 1, cols - 1)
    printf "%s", plain
    fflush()
}
function emit(s, c) {
    clearbar()
    if (color && c != "N" && c != "B") print ccode(c) s ESC "[0m"
    else print s
    fflush()
}
function classify(s,   l, p) {
    rtn = 0
    if (s ~ /^[ \t]*$/) return "B"
    if (s ~ /^    [a-z_0-9]+ +(up-to-date|updated|skipped|failed|pending|waiting|incomplete|needs-reconcile|not-attempted)( |$)/) {
        split(s, p, " ")
        if (p[2] == "failed") return "R"
        if (p[2] == "updated") return "G"
        if (p[2] == "pending" || p[2] == "waiting" || p[2] == "incomplete" || p[2] == "needs-reconcile") return "Y"
        return "D"
    }
    l = tolower(s)
    if (s ~ /✗/ || (l ~ RE_RED && l !~ RE_NEG)) return "R"
    if (l ~ /warn/) return "Y"
    if (l ~ RE_DIM) { rtn = 1; return "D" }
    if (l ~ /^[ \t]*ok:/) { rtn = 1; return "G" }
    if (l ~ RE_YEL) return "Y"
    if (l ~ RE_GRN) return "G"
    return "N"
}
function redact_basic(s,   rest, out, m, tok, pre, hdr) {
    rest = s; out = ""
    while (match(tolower(rest), "basic[ \t]+[a-z0-9+/=_-]+")) {
        m = substr(rest, RSTART, RLENGTH)
        pre = substr(rest, 1, RSTART - 1)
        out = out pre
        rest = substr(rest, RSTART + RLENGTH)
        tok = m
        sub("^[A-Za-z]+[ \t]+", "", tok)
        hdr = (tolower(pre) ~ /authorization[ \t]*[:=][ \t]*["']?$/)
        if (pre !~ /[A-Za-z0-9]$/ && (hdr || (length(tok) >= 8 && tok !~ /^[a-z]+$/))) m = substr(m, 1, 5) " ***"
        out = out m
    }
    return out rest
}
function redact_bot(s,   rest, out, m, n) {
    rest = s; out = ""
    while (match(rest, "[0-9]+:[A-Za-z0-9_-]+")) {
        m = substr(rest, RSTART, RLENGTH)
        n = index(m, ":")
        out = out substr(rest, 1, RSTART - 1)
        rest = substr(rest, RSTART + RLENGTH)
        if (n > 8 && length(m) - n >= 30) m = "[redacted]"
        out = out m
    }
    return out rest
}
function redact(s,   rest, out, m) {
    gsub("(ghp|gho|ghs|ghu)_[A-Za-z0-9]+", "[redacted]", s)
    gsub("github_pat_[A-Za-z0-9_]+", "[redacted]", s)
    gsub("glpat-[A-Za-z0-9_-]+", "[redacted]", s)
    gsub("xox[abprs]-[A-Za-z0-9-]+", "[redacted]", s)
    gsub("sk-(ant|proj)-[A-Za-z0-9_-]+", "[redacted]", s)
    gsub("(AKIA|ASIA)[0-9A-Z]+", "[redacted]", s)
    gsub("eyJ[A-Za-z0-9_-]+[.][A-Za-z0-9_-]+([.][A-Za-z0-9_-]*)?", "[redacted]", s)
    gsub("://[^/ \t@]+@", "://***@", s)
    gsub("[Bb]earer [A-Za-z0-9._~+=/-]+", "Bearer ***", s)
    s = redact_basic(s)
    s = redact_bot(s)
    rest = s; out = ""
    while (match(tolower(rest), RE_KV)) {
        m = substr(rest, RSTART, RLENGTH)
        out = out substr(rest, 1, RSTART - 1)
        rest = substr(rest, RSTART + RLENGTH)
        if (match(m, "[=:][ \t]*")) m = substr(m, 1, RSTART + RLENGTH - 1) "***"
        out = out m
    }
    return out rest
}
function show_all(   i) {
    decided = 1
    for (i = 1; i <= nbuf; i++) emit(buf[i], head_class(buf[i]))
    nbuf = 0
}
function head_class(s,   c) {
    c = classify(s)
    if (c == "N" && s ~ /^==> /) return "H"
    return c
}
function start(line) {
    nbuf = 0; decided = 0
    rules_only = (line ~ /^=+$/)
    buf[++nbuf] = line
    if (line ~ /^==> /) check_header(line)
}
function check_header(h,   c) {
    c = classify(h)
    if (h ~ RE_ALWAYS || c == "R" || tolower(h) ~ /warn|attention|restart|older|disabled|needs/) show_all()
}
BEGIN {
    ESC = sprintf("%c", 27)
    RE_RED = "(^|[^a-z0-9_-])(error|errors|failed|failure|fatal|aborted|panic)([^a-z0-9]|$)"
    RE_NEG = "(no|0|zero|without|non) (errors?|failures?|failed)|failed: 0"
    RE_DIM = "up-to-date|up to date|unchanged|is current|: current|matches the|already|no drift|no unconverged|nothing (to|was|written|changed|new)|no-op|skip|lean floor:|= pin|checking [0-9]+ tool|not behind|^[ \t]*none[.]?$|every .* matches|plugins installed from|none older|report only|guardrail-mode=|check mode"
    RE_YEL = "would |available|behind|stale|older|differ|pending|restart|needs|attention|unverified|refus|denied|missing|not installed|not found|drift|manual|operator|remedy|sudo|disabled|requires|required"
    RE_GRN = "updated|installed|restarted|rebuilt|refreshed|fast-forward|synced|success|(^|[^a-z])ok([^a-z]|$)"
    RE_ALWAYS = "update chain status|himmel updated|himmel update not complete|retired plugin|need a reload or a new session"
    RE_KV = "(api[_-]?key|token|secret|passw(or)?d)[ \t]*[=:][ \t]*([\"'].*|[^ \t]+)"
    decided = 1; nbuf = 0; rules_only = 0
}
{
    line = $0
    if (line == sent) { if (mode == "out") { clearbar(); fflush() } print "done" > ack; close(ack); next }
    if (mark != "" && index(line, mark) == 1) { marked(substr(line, length(mark) + 1)); next }
    if (logfile != "") { print redact(line) >> logfile; fflush(logfile) }
    if (mode == "err" || full) { emit(line, head_class(line)); next }
    if (line ~ /^==> /) {
        if (rules_only && !decided) { buf[++nbuf] = line; rules_only = 0; check_header(line) }
        else start(line)
        next
    }
    if (line ~ /^=+$/) {
        if (decided) { emit(line, "N"); next }
        if (rules_only) { buf[++nbuf] = line; next }
        start(line)
        next
    }
    c = classify(line)
    if (c == "B") {
        if (decided) emit(line, "B")
        else if (nbuf > 0) buf[++nbuf] = line
        next
    }
    if (decided) { emit(line, c); next }
    if (rtn) { buf[++nbuf] = line; next }
    show_all()
    emit(line, c)
}
AWK

upd_filter() {
    local bar="$UPD_BAR"
    [ "$1" != err ] || [ -t 2 ] || bar=0
    awk -v mode="$1" -v color="$UPD_COLOR" -v full="$UPD_FULL" -v logfile="$UPD_LOG" \
        -v bar="$bar" -v cols="$UPD_COLS" -v mark="$UPD_MARK" -v sent="$UPD_SENTINEL" -v ack="$UPD_FIFO_DIR/ack-$1" "$UPD_AWK_PROG"
}

upd_step() {
    [ -n "$UPD_MARK" ] || return 0
    UPD_STEP=$((UPD_STEP + 1))
    printf '%ss %s %s %s %s\n' "$UPD_MARK" "$UPD_STEP" "$UPD_STEPS" "$SECONDS" "$1"
}

upd_detail() {
    local l
    while IFS= read -r l; do
        printf '%s%s\n' "${UPD_LOG:+${UPD_MARK:+${UPD_MARK}d }}" "$l"
    done
}

upd_plugin_out() {
    local l
    while IFS= read -r l; do
        case "$l" in
            *[Ww][Aa][Rr][Nn]*) printf '%s\n' "$l" ;;
            *) printf '%s\n' "$l" | upd_detail ;;
        esac
    done
}

upd_quiet() { [ -n "$UPD_MARK" ] && [ -n "$UPD_LOG" ] && [ "$UPD_FULL" != 1 ]; }

upd_paint() {
    if [ "$UPD_COLOR" = 1 ]; then
        printf '\033[%sm%s\033[0m\n' "$1" "$2"
    else
        printf '%s\n' "$2"
    fi
}

upd_finish() {
    local rc=$? i=0
    set +e
    trap - EXIT
    printf '%s\n' "$UPD_SENTINEL"
    printf '%s\n' "$UPD_SENTINEL" >&2
    exec 1>&8 2>&9
    while [ "$i" -lt 100 ] && { [ ! -e "$UPD_FIFO_DIR/ack-out" ] || [ ! -e "$UPD_FIFO_DIR/ack-err" ]; }; do
        sleep 0.05
        i=$((i + 1))
    done
    exec 8>&- 9>&-
    rm -rf "$UPD_FIFO_DIR"
    if [ -n "$UPD_LOG" ]; then
        if cp -f "$UPD_LOG" "$UPD_LATEST.$$" 2>/dev/null; then
            chmod 600 "$UPD_LATEST.$$" 2>/dev/null
            mv -f "$UPD_LATEST.$$" "$UPD_LATEST" 2>/dev/null
        fi
        if [ "$rc" -ne 0 ]; then
            upd_paint "1;31" "✗ himmel-update failed (exit $rc) — full log: $UPD_LOG" >&2
        fi
    fi
    exit "$rc"
}

upd_setup_output() {
    local dir="${HIMMEL_UPDATE_LOG_DIR:-$HOME/.himmel/logs}" ts fifo base
    if [ -z "${NO_COLOR:-}" ] && [ "$UPD_NO_COLOR" != 1 ]; then
        if [ "$UPD_TTY_OUT" = 1 ] && [ "${TERM:-}" != dumb ]; then
            UPD_COLOR=1
        elif [ -n "${FORCE_COLOR:-}" ] && [ "$FORCE_COLOR" != 0 ]; then
            UPD_COLOR=1
        fi
    fi
    awk -v mode=out -v color=0 -v full=0 -v logfile= -v sent=x -v ack=/dev/null "$UPD_AWK_PROG" </dev/null >/dev/null 2>&1 || {
        upd_paint "33" "WARNING: no install log and no concise output — this awk cannot run the output filter" >&2
        return 0
    }
    UPD_FULL="$UPD_VERBOSE"
    [ "${1:-}" != "--only" ] || UPD_FULL=1
    ts=$(date +%Y%m%d-%H%M%S)
    if ( umask 077; mkdir -p "$dir" ) 2>/dev/null; then
        UPD_LOG="$dir/himmel-update-$ts.log"
        if ! ( umask 077; set -C; : > "$UPD_LOG" ) 2>/dev/null; then
            UPD_LOG="$dir/himmel-update-$ts-$$.log"
            ( umask 077; set -C; : > "$UPD_LOG" ) 2>/dev/null || UPD_LOG=""
        fi
        [ -z "$UPD_LOG" ] || chmod 600 "$UPD_LOG" 2>/dev/null || true
        UPD_LATEST="$dir/himmel-update-latest.log"
    fi
    base="$dir"
    if [ -z "$UPD_LOG" ]; then
        base="${TMPDIR:-$HOME}"
        upd_paint "33" "WARNING: no install log — could not create a file in $dir" >&2
    fi
    UPD_FIFO_DIR=$(mktemp -d "$base/.himmel-update-fifo.XXXXXX" 2>/dev/null) || { UPD_LOG=""; return 0; } # prim-ok: the fifo dir must sit in the private log dir and this script runs from checkouts that do not carry prim.sh
    fifo="$UPD_FIFO_DIR"
    if ! mkfifo "$fifo/out" "$fifo/err" 2>/dev/null; then
        rm -rf "$fifo"; UPD_LOG=""; return 0
    fi
    UPD_SENTINEL="@@himmel-update-done-$$-${RANDOM:-0}@@"
    if [ -n "$UPD_LOG" ]; then
        if [ "$UPD_FULL" = 1 ]; then
            upd_paint "2" "log: $UPD_LOG"
        else
            upd_paint "2" "log: $UPD_LOG  (-vvv prints the full output)"
        fi
    fi
    exec 8>&1 9>&2
    UPD_MARK="@@himmel-update-mark-$$-${RANDOM:-0}@@"
    if [ "$UPD_TTY_OUT" = 1 ] && [ "${TERM:-}" != dumb ] && [ "$UPD_FULL" != 1 ]; then UPD_BAR=1; UPD_COLS=${COLUMNS:-$(tput cols 2>/dev/null || echo 80)}; fi
    upd_filter out < "$fifo/out" >&8 &
    upd_filter err < "$fifo/err" >&9 &
    exec > "$fifo/out" 2> "$fifo/err"
    export HIMMEL_UPDATE_LOGGING=1
    trap upd_finish EXIT
}

upd_args=()
upd_skip_given=""
upd_skip_next=""
for upd_a in "$@"; do
    if [ -n "$upd_skip_next" ]; then
        upd_skip_given="$upd_skip_given,$upd_a"
        upd_skip_next=""
        continue
    fi
    case "$upd_a" in
        -v|-vv|-vvv|--verbose) UPD_VERBOSE=1 ;;
        --no-color) UPD_NO_COLOR=1 ;;
        --no-sudo) UPD_NO_SUDO=1 ;;
        --refresh-external) UPD_REFRESH_EXTERNAL=1 ;;
        --skip) upd_skip_next=1; upd_skip_given="$upd_skip_given," ;;
        *) upd_args+=("$upd_a") ;;
    esac
done
set -- ${upd_args[@]+"${upd_args[@]}"}
if [ -t 1 ]; then UPD_TTY_OUT=1; fi

case "${1:-}" in
    ""|--check|--dry-run|--versions|--only|--plugins-check|--rebuild-stale) ;;
    --graphify-only)
        shift
        set -- --only graphify "$@" ;;
    -h|--help)
        print_usage
        exit 0 ;;
    *)
        echo "update: unknown argument '$1' — nothing was run." >&2
        echo "        run with --help for usage." >&2
        exit 2 ;;
esac

UPD_ITEMS="pull marketplace jira_cli config_ui statechart bypass_daemon cgroup_watch telegram afk_helper qmd_fork hermes luna_template graphify graph marketplaces toolchain clis plugins plugin-refresh tools drift drift-check env_migration t3_providers agy_profiles harness_links tmp_reap" # t13b-ok: step names only, starts nothing
UPD_SKIP_MORE="codex luna_mcp"

if [ -n "$upd_skip_given" ]; then
    case "${1:-}" in
        ""|--check|--dry-run) ;;
        *)
            echo "update: --skip works with the full update and with --check only — nothing was run." >&2
            exit 2 ;;
    esac
    IFS=', ' read -r -a upd_names <<< "${upd_skip_given//$'\n'/ }"
    for upd_a in ${upd_names[@]+"${upd_names[@]}"}; do
        [ -n "$upd_a" ] || continue
        case " $UPD_ITEMS $UPD_SKIP_MORE " in
            *" $upd_a "*) case " $UPD_SKIP " in *" $upd_a "*) ;; *) UPD_SKIP="${UPD_SKIP:+$UPD_SKIP }$upd_a" ;; esac ;;
            *)
                echo "update --skip: unknown item '$upd_a' — nothing was run. One of: $UPD_ITEMS $UPD_SKIP_MORE" >&2
                exit 2 ;;
        esac
    done
    if [ -n "$upd_skip_next" ] || [ -z "$UPD_SKIP" ]; then
        echo "update --skip: needs a name — nothing was run. One of: $UPD_ITEMS $UPD_SKIP_MORE" >&2
        exit 2
    fi
fi

case "${1:-}" in
    ""|--check|--dry-run|--only|--rebuild-stale)
        [ "${HIMMEL_UPDATE_LOGGING:-}" = 1 ] || upd_setup_output "${1:-}" ;;
esac

load_dotenv HIMMEL_UPDATE_AUTOSTASH

if [ "${1:-}" = "--plugins-check" ]; then
    report_plugin_gap
    warn_doc_guard_off "$ROOT"
    exit 0
fi

case "${1:-}" in
    "") report_pending_migrations apply ;;
    --check|--dry-run) report_pending_migrations check ;;
esac

if [ ! -e "$ROOT/.git" ] && { [ "${1:-}" != "--plugins-check" ] && [ "${1:-}" != "--versions" ] && [ "${1:-}" != "--rebuild-stale" ] && { [ "${1:-}" != "--only" ] || [ "${2:-}" = "pull" ]; }; }; then
    if [ -L "$(dirname "$ROOT")/current" ] && [ "$(dirname "$ROOT")/current" -ef "$ROOT" ]; then
        NONGIT_ROUTE="run \`himmelctl update\` — this is a versioned release-tarball install ($(dirname "$ROOT")/current), which it updates by download, sha256 verify, extract into a new version directory and an atomic swap of current"
    else
        NONGIT_ROUTE="update through the package manager that installed it (Arch: pacman -Syu himmel), or download the next release tarball from the releases page, verify its sha256 checksum and extract it into a fresh directory (or remove $ROOT first) — extracting over the existing tree keeps files the new release deleted"
    fi
    if [ "${1:-}" != "--check" ] && [ "${1:-}" != "--dry-run" ]; then
        echo "update: $ROOT is not a git checkout (no .git), so there is no upstream to pull — nothing was changed." >&2
        echo "        To update it, $NONGIT_ROUTE." >&2
        exit 1
    fi
    echo "install:  $ROOT (not a git checkout)"
    # shellcheck source=lib/release-check.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$ROOT/scripts/lib/release-check.sh" ] && . "$ROOT/scripts/lib/release-check.sh"; } 2>/dev/null; then
        echo "status:   could not check for a newer release — $ROOT/scripts/lib/release-check.sh is missing or unreadable (broken install)."
        echo "          To update it, $NONGIT_ROUTE."
        exit 0
    fi
    if ! nongit_installed=$(release_installed_version "$ROOT"); then
        echo "status:   could not check for a newer release — no readable VERSION file in $ROOT, so the installed version is unknown."
        echo "          To update it, $NONGIT_ROUTE."
        exit 0
    fi
    echo "version:  $nongit_installed"
    nongit_rc=0
    release_fetch_latest || nongit_rc=$?
    case "$nongit_rc" in
        0)
            echo "latest:   $RELEASE_LATEST_TAG"
            if release_is_older "$nongit_installed" "$RELEASE_LATEST_TAG"; then
                echo "status:   $RELEASE_LATEST_TAG is available (installed $nongit_installed). /himmel-ops:himmel-update cannot pull this install — $NONGIT_ROUTE."
            else
                echo "status:   up to date — nothing newer than $RELEASE_LATEST_TAG has been released."
            fi ;;
        3)
            echo "latest:   none"
            echo "status:   no release has been published yet — nothing to update to." ;;
        *)
            echo "latest:   unknown"
            echo "status:   could not check for a newer release (${RELEASE_FAIL_REASON:-unknown}) — nothing was confirmed either way, so this is NOT a statement that the install is current. Retry, or see $HIMMEL_RELEASES_PAGE."
            echo "          To update it, $NONGIT_ROUTE." ;;
    esac
    exit 0
fi

if [ "${1:-}" = "--only" ]; then
    only_item="${2:-}"
    if [ -z "$only_item" ]; then
        echo "update --only: needs an item — one of: $UPD_ITEMS" >&2
        exit 2
    fi
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
    only_rc=0
    case "$only_item" in
        pull)
            if is_dirty_tracked "$ROOT"; then
                if [ "${HIMMEL_UPDATE_AUTOSTASH:-}" = "1" ]; then
                    echo "update --only pull: dirty tree — HIMMEL_UPDATE_AUTOSTASH=1, autostashing local changes around the pull." >&2
                else
                    echo "update --only pull: checkout has uncommitted changes — refusing to pull into a dirty tree." >&2
                    echo "        (or set HIMMEL_UPDATE_AUTOSTASH=1 to autostash them around the pull)." >&2
                    exit 1
                fi
            fi
            PULL_HEAD_BEFORE=$(git rev-parse HEAD 2>/dev/null || echo "")
            update_pull || only_rc=1 ;;
        marketplace)   update_marketplace apply || only_rc=1 ;;
        jira_cli)      update_jira_cli apply    || only_rc=1 ;;
        config_ui)     update_config_ui force   || only_rc=1 ;;
        statechart)    update_statechart_renderer apply || only_rc=1 ;;
        bypass_daemon) update_bypass_daemon force || only_rc=1 ;; # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
        cgroup_watch)  update_cgroup_watch apply || only_rc=1 ;;
        telegram)      update_telegram_bridge force || only_rc=1 ;;
        afk_helper)    update_afk_helper apply ;;
        qmd_fork)      update_qmd_fork apply    || only_rc=1 ;;
        hermes)        run_hermes_step apply    || only_rc=1 ;;
        luna_template) update_luna_template apply || only_rc=1 ;;
        graphify)      sync_graphify ;;
        graph)         sync_graph apply ;;
        marketplaces)  UPD_REFRESH_EXTERNAL=1 sync_marketplaces ;;
        toolchain)     report_toolchain apply ;;
        clis)          sync_agent_clis apply || only_rc=1 ;;
        plugins)       report_plugin_gap ;;
        plugin-refresh) chain_rc=0; refresh_drifted_plugin_caches apply; only_rc=$chain_rc ;;
        tools)         sync_probe_tools apply || only_rc=1 ;;
        drift)         report_drift apply ;;
        drift-check)   report_drift check ;;
        env_migration) run_env_migration apply || only_rc=1 ;;
        t3_providers)  sync_t3_providers || only_rc=1 ;;
        agy_profiles)  sync_agy_profiles || only_rc=1 ;;
        harness_links) sync_harness_links || only_rc=1 ;;
        tmp_reap)      sync_tmp_reap || only_rc=1 ;;
        *)
            echo "update --only: unknown item '$only_item' — one of: $UPD_ITEMS" >&2
            exit 2 ;;
    esac
    report_qmd_daemon_restart
    report_qmd_bun_missing
    print_status_table
    report_session_restart_required
    exit "$only_rc"
fi

if [ "${1:-}" = "--rebuild-stale" ]; then
    rebuild_rc=0
    rebuild_stale || rebuild_rc=$?
    exit "$rebuild_rc"
fi

if [ "${1:-}" = "--versions" ]; then
    VER_FILE=$(mktemp "${TMPDIR:-/tmp}/himmel-versions.XXXXXX")
    trap 'rm -f "$VER_FILE"' EXIT
    if [ ! -e "$ROOT/.git" ]; then
        _ver_nongit_row
    else
        versions_pull_rc=0
        check_pull >/dev/null || versions_pull_rc=$?
        [ "$versions_pull_rc" -ne 2 ] || exit 2
    fi
    {
        report_plugin_gap || true
        update_jira_cli check || true
        update_qmd_fork check || true
        run_hermes_step check || true
        update_luna_template check || true
        report_toolchain check || true
        sync_probe_tools check || true
        sync_agent_clis check || true
        _ver_pm_rows
    } >/dev/null 2>&1
    versions_rc=0
    print_versions_table || versions_rc=$?
    exit "$versions_rc"
fi

UPD_CHAIN=(
    "hard|pull|update_pull|git pull --ff-only"
    "hard|marketplace|update_marketplace apply|claude plugin marketplace update himmel|marketplace"
    "hard|jira_cli|update_jira_cli apply|jira CLI dist rebuild (scripts/jira/dist)|jira CLI"
    "hard|qmd_fork|update_qmd_fork apply|qmd fork update|qmd"
    "apart|hermes|run_hermes_step apply|hermes update|hermes"
    "hard|luna_template|update_luna_template apply|luna template upgrade (LUNA_VAULT_PATH)|luna template"
)
UPD_MIGRATE=(
    "soft|env_migration|run_env_migration apply|env file migration|.env migration"
    "soft|-|run_cron_runner_migration apply|scheduled job runner path migration"
)
UPD_TAIL=(
    "hard|codex|clear_retired_harness_entries apply|removal of retired harness entries|retired entries"
    "hard|codex|update_codex apply|codex plugin re-sync of the default set, hooks.json sanitize|codex plugin"
    "hard|-|update_antigravity_backstop apply|antigravity user-scope hook backstop|antigravity backstop"
    "soft|clis|sync_agent_clis apply|Claude Code and Codex programs|agent CLIs"
    "hard|-|rewire_statusline|status line wiring in Claude settings"
    "hard|graphify|sync_graphify|graphify program pin|graphify"
    "soft|-|retire_map_program|the graphify plugin switch himmel wrote in Claude settings"
    "soft|graph|sync_graph apply|published code graph|graph data"
    "soft|config_ui|update_config_ui apply|config UI rebuild and restart|config UI"
    "soft|statechart|update_statechart_renderer apply|statechart renderer|statechart renderer"
    "soft|luna_mcp|update_luna_mcp|luna-mcp rebuild and restart|luna MCP"
    "soft|bypass_daemon|update_bypass_daemon apply|bypass daemon restart|bypass launcher" # t13b-ok: names the existing step, starts nothing
    "chain|cgroup_watch|update_cgroup_watch apply|memory watcher|cgroup watch"
    "soft|telegram|update_telegram_bridge apply|telegram bridge restart|telegram bridge"
    "hard|marketplaces|sync_marketplaces|installed marketplaces catch-up|marketplaces"
    "hard|-|plugin_prune apply|prune of stale himmel plugin entries"
    "hard|-|install_missing_himmel_plugins apply|install of enabled himmel plugins that are missing|missing plugins"
    "hard|-|update_installed_plugins apply|installed plugin version catch-up|plugin versions"
    "hard|plugin-refresh|refresh_drifted_plugin_caches apply|himmel plugin version and cache refresh|plugin caches"
    "hard|plugins|report_plugin_gap|plugin install state (report only)|plugin set"
    "hard|-|reconcile_plugins apply|lean plugin set reconcile (writes only with HIMMEL_RECONCILE_PLUGINS)"
    "hard|-|offer_retired_plugin_removal apply|retired plugin removal (asks first)"
    "hard|-|report_cadence_stale apply|stale scheduled job runners"
    "hard|-|report_qmd_bun_missing|qmd programs (report only)"
    "hard|afk_helper|update_afk_helper apply|afk-sudo root helper|root helper"
    "hard|toolchain|report_toolchain apply|node, npm and bun toolchain|toolchain"
    "soft|tools|sync_probe_tools apply|station tools|station tools"
    "hard|-|report_guardrail_block|guardrail mode (report only)"
    "hard|-|report_dependency_readiness|dependency readiness (report only)"
    "hard|-|update_station_facts|station facts block"
    "hard|-|ensure_bus_state_dirs|message bus state folders"
    "hard|-|restart_qmd_after_build|qmd server restart after a new build"
    "hard|drift|report_drift apply|drift convergence (install profile, Codex registration, morning report job)|installer drift"
    "soft|agy_profiles|sync_agy_profiles|Antigravity profiles in T3|harness profiles"
    "soft|t3_providers|sync_t3_providers|T3 provider instances"
    "soft|harness_links|sync_harness_links|skill links for other agents"
    "soft|tmp_reap|sync_tmp_reap|disk temp cleaner (hourly job)"
)

update_station_facts() {
    [ ! -f "$ROOT/scripts/lib/station-facts-block.sh" ] || bash "$ROOT/scripts/lib/station-facts-block.sh" --update || true
}

restart_qmd_after_build() {
    report_qmd_daemon_restart
}

upd_run_step() {
    local how id cmd label
    IFS='|' read -r how id cmd _ label <<<"$1"
    [ -z "$label" ] || upd_step "$label"
    skipped "$id" && return 0
    case "$how" in
        soft) $cmd || true ;;
        chain) $cmd || chain_rc=1 ;;
        *) $cmd ;;
    esac
}

upd_print_parts() {
    local step id part
    echo ""
    echo "==> what a real run goes through"
    echo "    - handover fleet manifest renames (rewrites *.fleet.json, keeps a backup)"
    for step in "${UPD_CHAIN[@]}" "${UPD_MIGRATE[@]}" "${UPD_TAIL[@]}"; do
        IFS='|' read -r _ id _ part _ <<<"$step"
        if skipped "$id"; then part="$part (left out with --skip)"; fi
        echo "    - $part"
    done
    echo "    - gap audit offer (asks first)"
    echo "    - Codex hook approval check (report only)"
    echo "    - restart notice for running sessions (report only)"
    echo "    - station proof run (scripts/proof/run.sh)"
}

if [ "${1:-}" = "--check" ] || [ "${1:-}" = "--dry-run" ]; then
    UPD_STEPS=27
    check_pull_rc=0
    upd_step "checkout"
    step pull check_pull || check_pull_rc=$?
    case "$check_pull_rc" in
        0) ;;
        10|11)
            step plugins report_plugin_gap
            upd_print_parts
            [ -z "$UPD_SKIP" ] || print_status_table
            exit 0 ;;
        *) exit "$check_pull_rc" ;;
    esac
    skipped drift-check || step drift prefetch_drift
    upd_step "plugin set"
    step plugins report_plugin_gap
    reconcile_plugins check
    offer_retired_plugin_removal check
    upd_step "marketplace"
    step marketplace update_marketplace check || true
    upd_step "jira CLI"
    step jira_cli update_jira_cli check || true
    upd_step "config UI"
    step config_ui update_config_ui check || true
    upd_step "statechart renderer"
    step statechart update_statechart_renderer check || true
    upd_step "bypass launcher"
    step bypass_daemon update_bypass_daemon check || true # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
    upd_step "cgroup watch"
    step cgroup_watch update_cgroup_watch check || true
    upd_step "telegram bridge"
    step telegram update_telegram_bridge check || true
    upd_step "qmd"
    step qmd_fork update_qmd_fork check || true
    upd_step "hermes"
    step hermes run_hermes_step check || true
    upd_step "retired entries"
    step codex clear_retired_harness_entries check
    upd_step "codex plugin"
    step codex update_codex check || true
    upd_step "antigravity backstop"
    update_antigravity_backstop check || true
    upd_step "agent CLIs"
    step clis sync_agent_clis check || true
    upd_step "luna template"
    step luna_template update_luna_template check || true
    upd_step "marketplaces"
    step marketplaces sync_marketplaces check || true
    upd_step "graph data"
    step graph sync_graph check || true
    plugin_prune check || true
    upd_step "missing plugins"
    install_missing_himmel_plugins check || true
    upd_step "plugin versions"
    update_installed_plugins check || true
    upd_step "plugin caches"
    step plugin-refresh refresh_drifted_plugin_caches check || true
    report_cadence_stale
    report_qmd_bun_missing
    upd_step "root helper"
    step afk_helper update_afk_helper check
    upd_step "toolchain"
    step toolchain report_toolchain check
    upd_step "station tools"
    step tools sync_probe_tools check || true
    report_guardrail_block
    upd_step "installer drift"
    skipped drift-check || step drift report_drift check
    upd_step ".env migration"
    step env_migration run_env_migration check || true
    upd_step "cron runners"
    run_cron_runner_migration check || true
    retire_map_program --check || true
    upd_print_parts
    print_status_table
    exit 0
fi

branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")

if ! skipped pull && is_dirty_tracked "$ROOT"; then
    if [ "${HIMMEL_UPDATE_AUTOSTASH:-}" = "1" ]; then
        echo "" >&2
        echo "update: dirty tree — HIMMEL_UPDATE_AUTOSTASH=1, autostashing local changes around the pull." >&2
    else
        echo "" >&2
        echo "update: checkout has uncommitted changes — refusing to pull into a dirty tree." >&2
        echo "        commit or stash your changes, then re-run." >&2
        echo "        (or set HIMMEL_UPDATE_AUTOSTASH=1 to autostash them around the pull)." >&2
        exit 1
    fi
fi

_session_table() {
    local cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" installed known rows spec path name mp src rel bin
    bin="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
    printf 'claude\t%s\n' "$(_cli_bare_version "$("$bin" --version 2>/dev/null </dev/null || true)")"
    installed="${HIMMEL_INSTALLED_PLUGINS_JSON:-$cfg/plugins/installed_plugins.json}"
    known="$cfg/plugins/known_marketplaces.json"
    [ -f "$installed" ] || return 0
    rows="$(jq -r '.plugins // {} | to_entries[] | "\(.key)\t\([.value[]? | select(.scope == "user") | .installPath][0] // "")"' "$installed" 2>/dev/null)" \
        || { printf 'unread\t%s\n' "$installed"; return 0; }
    while IFS=$'\t' read -r spec path; do
        [ -n "$spec" ] || continue
        name="${spec%@*}"; mp="${spec##*@}"; src=""
        [ ! -f "$known" ] || src="$(jq -r --arg m "$mp" '(.marketplaces // .)[$m] // {} | select(.source.source? == "directory") | .installLocation // .source.path // empty' "$known" 2>/dev/null)" || src=""
        if [ -n "$src" ]; then
            rel="$(jq -r --arg n "$name" '.plugins[]? | select(.name == $n) | .source | strings' "$src/.claude-plugin/marketplace.json" 2>/dev/null)" || rel=""
            [ -z "$rel" ] || path="$src/$rel"
        fi
        printf '%s\tfolder %s\n' "$spec" "$path"
        [ ! -f "$path/hooks/hooks.json" ] || jq -r --arg s "$spec" '(.hooks // {}) | to_entries[] | .key as $e | .value[] | (.matcher // "") as $m | .hooks[] | "\($e) \($m) \(.command // .prompt // "")" | gsub("[\r\n\t]+"; " ") | "\($s)\t\(.)"' "$path/hooks/hooks.json" 2>/dev/null \
            || printf 'unread\t%s\n' "$path/hooks/hooks.json"
    done <<EOF
$rows
EOF
}

report_running_sessions() {
    local after plugins old new what=""
    after="$(_session_table | LC_ALL=C sort)"
    old="$(printf '%s\n' "$SESSION_TABLE" | awk -F'\t' '$1 == "claude" {print $2}')"
    new="$(printf '%s\n' "$after" | awk -F'\t' '$1 == "claude" {print $2}')"
    plugins="$(printf '%s\n' "$SESSION_TABLE" == "$after" \
        | awk '$0 == "==" { now = 1; next } { n[$0] += now ? 1 : -1 }
            END { for (l in n) if (n[l]) { split(l, f, "\t"); if (f[1] != "claude" && f[1] != "unread") print f[1] } }' \
        | LC_ALL=C sort -u | tr '\n' ' ')"
    plugins="${plugins% }"
    [ -z "$plugins" ] || what="reload: $plugins"
    [ "$old" = "$new" ] || what="${what:+$what; }new session: Claude Code ${old:-?} -> ${new:-?}"
    if [ -z "$old" ] || [ -z "$new" ]; then
        what="${what:+$what; }new session: Claude Code's version could not be read"
    fi
    if ! command -v jq >/dev/null 2>&1 || printf '%s\n' "$SESSION_TABLE" "$after" | grep '^unread' >/dev/null; then
        what="${what:+$what; }new session: the plugin tables could not be read"
    fi
    [ -n "$what" ] || [ -z "$(report_session_restart_required)" ] || return 0
    echo ""
    if [ -z "$what" ]; then
        echo "==> this update changed no plugin check and no Claude Code version; changed skills, commands and MCP servers need a reload or a new session"
    else
        echo "==> these need a reload or a new session: $what"
    fi
}

chain_rc=0
SESSION_TABLE="$(_session_table | LC_ALL=C sort)" || SESSION_TABLE=""
hermes_rc=0
UPD_STEPS=29

upd_step "checkout"
PULL_HEAD_BEFORE=$(git rev-parse HEAD 2>/dev/null || echo "")
chain_n=0
for step in "${UPD_CHAIN[@]}"; do
    [ "$chain_rc" -eq 0 ] || break
    chain_n=$((chain_n + 1))
    IFS='|' read -r how id cmd part label <<<"$step"
    if skipped "$id"; then
        [ "$id" != pull ] || pull_floor_gate || chain_rc=1
        continue
    fi
    [ "$chain_n" -eq 1 ] && part="$part (branch: $branch)" || echo ""
    [ -z "$label" ] || upd_step "$label"
    echo "==> [$chain_n/${#UPD_CHAIN[@]}] $part"
    if ! $cmd; then
        if [ "$how" = apart ]; then hermes_rc=1; else chain_rc=1; fi
    fi
done

if [ "$chain_rc" -eq 0 ]; then
    for step in "${UPD_MIGRATE[@]}"; do
        upd_run_step "$step"
    done
fi

report_dependency_readiness() {
    local lib="$ROOT/scripts/lib/dependency-readiness.sh"
    echo ""
    echo "==> dependency readiness"
    if [ ! -f "$lib" ]; then echo "    skip: dependency-readiness.sh not found."; return 0; fi
    # shellcheck source=scripts/lib/dependency-readiness.sh
    # shellcheck disable=SC1091
    . "$lib"
    local out; out="$(REPO_ROOT="$ROOT" dependency_readiness_scan 2>/dev/null)"
    local total; total="$(printf '%s\n' "$out" | grep -c '^READY-DRIFT ' || true)"
    if [ "${total:-0}" -eq 0 ]; then
        echo "    OK: no enabled skill missing its declared key, no ready toolkit mis-marked disabled."
        return 0
    fi
    echo "    $total dependency-readiness finding(s) (presence-only, key values never read):"
    printf '%s\n' "$out" | grep '^READY-DRIFT key-missing ' | awk '{print "      · "$3" is enabled but "$4" is absent/blank"}'
    printf '%s\n' "$out" | grep '^READY-DRIFT doc-disabled ' | awk '{print "      · "$3" is enabled+keyed but a doc still marks its toolkit disabled"}'
    return 0
}

CODEX_HOOKS_UNAPPROVED=0
check_codex_hook_trust() {
    local probe="$ROOT/scripts/codex/hook-trust-probe.mjs" out="" rc=0 why=""
    if [ ! -f "$probe" ] || ! command -v node >/dev/null 2>&1; then
        why="node or scripts/codex/hook-trust-probe.mjs is missing"
    else
        out="$(node "$probe" "$ROOT" 2>/dev/null)" || rc=$?
        [ "$rc" -ne 10 ] || CODEX_HOOKS_UNAPPROVED="$(printf '%s\n' "$out" | grep -c '^off' || true)"
        why="$(printf '%s\n' "$out" | awk -F '\t' '$1 == "unchecked" {print $2; exit}')"
        if [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep '^trusted' >/dev/null; then return 0; fi
        [ -n "$why" ] || [ "$rc" -eq 10 ] || why="the probe gave no result (exit $rc)"
    fi
    [ -n "$why" ] || return 0
    echo ""
    echo "==> attention: codex hook approval"
    echo "    WARNING: codex hook approval not checked: $why"
}

report_codex_hook_trust() {
    local primary
    [ "$CODEX_HOOKS_UNAPPROVED" -gt 0 ] || return 0
    primary="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && primary="${primary%/.git}" || primary="$ROOT"
    echo ""
    echo "==> attention: codex hook approval"
    echo "    WARNING: $CODEX_HOOKS_UNAPPROVED himmel hook entries are not approved in Codex, so Codex does not run them. Where an older version was approved, Codex refuses every shell command until you approve the new one, in running threads too."
    echo "    Fix: open codex in the primary checkout ($primary), run /hooks, review and approve. An open Codex thread then goes on; restart it only if it is still refused."
}

ensure_bus_state_dirs() {
    local state="${XDG_STATE_HOME:-}" d
    case "$state" in /*) ;; *) state="$HOME/.local/state" ;; esac
    [ -e "$state" ] || mkdir -p "$(dirname "$state")" 2>/dev/null || true
    for d in "$state" "$state/himmel" "$state/himmel/bus"; do
        [ -e "$d" ] || mkdir -m 700 "$d" 2>/dev/null || true
    done
    return 0
}

UPD_STEP=7
for step in "${UPD_TAIL[@]}"; do
    upd_run_step "$step"
done

_note_services
print_status_table

gap_audit_offer_safe() {
    local lib="$ROOT/scripts/lib/gap-audit.sh"
    [ -f "$lib" ] || return 0
    # shellcheck source=scripts/lib/gap-audit.sh
    # shellcheck disable=SC1091
    (
        if skipped hermes; then
            export HERMES_HOME=/nonexistent/himmel-hermes-left-out HERMES_PY=''
        fi
        . "$lib" && GAP_AUDIT_ROOT="$ROOT" gap_audit_offer
    ) 2>/dev/null || true
}

if [ "$hermes_rc" -ne 0 ]; then
    echo "" >&2
    echo "update: the hermes step failed — see the hermes row above; a failed hermes step does not stop the other steps." >&2
    chain_rc=1
fi

if [ "$chain_rc" -ne 0 ]; then
    gap_audit_offer_safe
    check_codex_hook_trust
    report_running_sessions || true
    report_session_restart_required
    report_codex_hook_trust
    exit 1
fi

if [ -z "$UPD_LEFT" ]; then
    printf '\n==> himmel updated.\n'
else
    printf '\n==> himmel update not complete; the last line says what was skipped.\n'
fi
skipped hermes || cat <<'EOF'
    - hermes (if installed) was pulled + reinstalled; restart its gateway to
      pick up changes (docs/hermes-runbook.md).
EOF
case "$STATUS_luna_template" in
    needs-reconcile)
        echo "    - the luna template step withheld local edits in the vault (see the"
        echo "      luna_template row above) — reconcile them, then re-run to stamp it."
        ;;
    updated)
        echo "    - the luna template step refreshed template-owned vault files —"
        echo "      journal/notes/clips are never touched."
        ;;
    up-to-date)
        echo "    - the luna template step ran — vault was already current with the"
        echo "      template (journal/notes/clips are never touched)."
        ;;
esac
gap_audit_offer_safe
check_codex_hook_trust
report_running_sessions || true
report_session_restart_required
[ ! -f "$ROOT/scripts/proof/run.sh" ] || bash "$ROOT/scripts/proof/run.sh" </dev/null || true
report_codex_hook_trust
[ -z "$UPD_LEFT" ] || printf '\n==> attention: himmel update is NOT complete — skipped: %s\n' "$UPD_LEFT"
