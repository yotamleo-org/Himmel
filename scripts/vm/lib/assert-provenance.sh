#!/usr/bin/env bash
# assert-provenance.sh — the named checks of the install-provenance round trip; runs ON the guest and only reports.
# Each check is one line: CHECK <group> <direction> <PASS|FAIL|SKIP> <name> — <detail>. Exit 0 after reporting; 2 when an input is missing.
# shellcheck disable=SC2016 # jq programs and literal shell lines are single-quoted on purpose.
set -u
export LC_ALL=C

[ "${HIMMEL_RT_GUEST:-}" = 1 ] || { echo "assert-provenance.sh: refusing: guest-only (set HIMMEL_RT_GUEST=1 on the guest)" >&2; exit 2; }
H="$HOME"
D="$(cd "$(dirname "$0")" && pwd)"
ST="$D/seed-state"
PURGE="${RT_PURGE:-0}"
PROFILE="${RT_PROFILE:-core}"
QMD="${RT_QMD:-0}"
UPDATE="${RT_UPDATE:-0}"
SYS="${RT_SYS:-0}"
INV="${INV_BASE:-/tmp}"
for f in "$INV"/inv-{A,B,C}/home.{meta,sha} "$D/seeded.list" "$D/state.list" "$ST/settings.json"; do
    [ -f "$f" ] || { echo "assert-provenance.sh: missing input $f" >&2; exit 2; }
done
if [ "$SYS" = 1 ]; then
    [ -n "${RT_SYS_CHURN_FILE:-}" ] || { echo "assert-provenance.sh: missing input: RT_SYS_CHURN_FILE is unset" >&2; exit 2; }
    for f in "$INV"/inv-{A,C}/{sys.meta,etc.sha,pkgs.txt} "$RT_SYS_CHURN_FILE"; do
        [ -f "$f" ] || { echo "assert-provenance.sh: missing input $f" >&2; exit 2; }
    done
fi

check() {
    printf 'CHECK %s %s %s %s — %s\n' "$1" "$2" "$3" "$4" "$5"
}
ok() {
    local g="$1" dir="$2" n="$3" det="$4"; shift 4
    if "$@" >/dev/null 2>&1; then check "$g" "$dir" PASS "$n" "ok"; else check "$g" "$dir" FAIL "$n" "$det"; fi
}
rel() { printf '~%s' "${1#"$H"}"; }
sha_of() { awk -v p="$2" 'substr($0, 67) == p { print substr($0, 1, 64) }' "$INV/inv-$1/home.sha"; }
meta_of() { awk -F'\t' -v p="$2" '$4 == p { print $1 "\t" $2 "\t" $5 }' "$INV/inv-$1/home.meta"; }

S="$H/.claude/settings.json"
SEEDS="$ST/settings.json"
L="$D/ledger-B.jsonl"
PL="$H/.claude/plugins"
MK="$PL/marketplaces"
led_units() {
    [ -f "$L" ] || return 0
    jq -rs --arg k "$1" '[.[] | select(.kind == $k and .op == "register" and (.unit // "") != "")]
        | group_by(.unit) | .[] | "\(.[0].unit)\t\(.[0].preexisted)"' "$L" 2>/dev/null
}
OURS_PLUGINS=$(jq -sc '[.[] | select(.kind == "plugin" and .op == "register" and .preexisted == false) | .unit]' "$L" 2>/dev/null) || OURS_PLUGINS='[]'
NODFLT='(if type == "object" then with_entries(select(.key as $x | ($f | has($x) | not) or .value != $f[$x])) else . end
            | if type == "object" and (.declinedPlugins | type) == "array" then .declinedPlugins |= map(select(. as $n | ($n | tostring | endswith("@himmel") | not) and ('"${OURS_PLUGINS:-[]}"' | index($n) | not))) else . end
            | if type == "object" and .declinedPlugins == [] then del(.declinedPlugins) else . end)'
json_delta() {
    local empty_obj='{}'
    jq -rn --slurpfile a "$1" --slurpfile c "$2" --argjson k "${3:-[]}" --argjson f "${4:-$empty_obj}" '
        def nodflt: '"$NODFLT"';
        ($k | map([.])) as $d | ($a[0] | delpaths($d) | nodflt) as $A | ($c[0] | delpaths($d) | nodflt) as $C
        | def leaves: paths((type != "object" and type != "array") or length == 0);
          [($A | leaves), ($C | leaves)] | unique
        | map(select(. as $q | ($A | getpath($q)) != ($C | getpath($q))))
        | map(. as $q | ($q | map(tostring) | join(".")) + "=" + ($A | getpath($q) | tojson | .[:40])
            + "->" + ($C | getpath($q) | tojson | .[:40]))
        | if length > 0 then join(", ")
          else "no value differs; key order A=" + ($a[0] | keys_unsorted | join(",")) + " C=" + ($c[0] | keys_unsorted | join(","))
          end' 2>/dev/null
}
MKT_PRE_A=" "
while IFS=$'\t' read -r m pre; do
    case "$m" in ''|*[!A-Za-z0-9._-]*) continue ;; esac
    [ "$pre" = true ] && [ -n "$(meta_of A "$MK/$m")" ] && MKT_PRE_A="$MKT_PRE_A$m "
done < <(led_units marketplace)
CLI_DEFAULTS='{"theme":"dark","preferredNotifChannel":"auto","verbose":false,"editorMode":"normal","autoCompactEnabled":true,"autoScrollEnabled":true,"showTurnDuration":true,"numStartups":0}'
CLI_KEYS='["firstStartTime","firstStartVersion","hasResetAutoModeOptInForDefaultOffer","machineID","migrationVersion","opusProMigrationComplete","seenNotifications","sonnet1m45MigrationComplete","userID"]'

while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ "$p" = "$H/.claude.json" ]; then
        if [ -z "$(meta_of C "$p")" ]; then
            check identity too-much FAIL claude-json-restored "removed (present at A)"
        elif jq -en --slurpfile a "$ST/claude.json" --slurpfile c "$p" --argjson k "$CLI_KEYS" --argjson f "$CLI_DEFAULTS" '
                def nodflt: '"$NODFLT"';
                ($k | map([.])) as $d | ($a[0] | delpaths($d) | nodflt) == ($c[0] | delpaths($d) | nodflt)' >/dev/null 2>&1; then
            check identity identity PASS claude-json-restored "equal to A outside the CLI's own keys and defaults"
        else
            check identity identity FAIL claude-json-restored "differs from A outside the CLI's own keys at: $(json_delta "$ST/claude.json" "$p" "$CLI_KEYS" "$CLI_DEFAULTS")"
        fi
        continue
    fi
    case "$p" in "$MK"/*/.claude-plugin/marketplace.json)
        m=${p#"$MK"/}; m=${m%%/*}
        if [ "${MKT_PRE_A#* "$m" }" != "$MKT_PRE_A" ] && [ -n "$(meta_of C "$p")" ]; then
            check identity identity PASS "seeded:$(rel "$p")" "not compared: the CLI refreshed marketplace $m (registered at A) during install-plugins.sh's marketplace add"
            continue
        fi ;;
    esac
    ma=$(meta_of A "$p") mc=$(meta_of C "$p")
    if [ "$PURGE" = 1 ] && [ "$p" = "$H/.himmel/config.json" ]; then
        if [ -z "$mc" ]; then check state too-little PASS "state-purged:${p#"$H"/}" "gone (manifest row himmel-config-json: removed with --purge-state)"
        else check state too-little FAIL "state-purged:${p#"$H"/}" "still present after --purge-state"; fi
        continue
    fi
    if [ -z "$mc" ]; then
        check identity too-much FAIL "seeded:$(rel "$p")" "removed (present at A)"
    elif [ "$(sha_of A "$p")" != "$(sha_of C "$p")" ]; then
        delta="" acopy=""
        case "$p" in
            "$H/.claude/settings.json") acopy="$ST/settings.json" ;;
            "$H/proj/.claude/settings.json") acopy="$ST/proj-settings.json" ;;
        esac
        if [ -n "$acopy" ] && jq -en --slurpfile a "$acopy" --slurpfile c "$p" '$a[0] == $c[0]' >/dev/null 2>&1; then
            check identity identity PASS "seeded:$(rel "$p")" "same JSON values as A; only the key order differs (the Claude Code CLI's own serialization)"
            continue
        fi
        [ -z "$acopy" ] || delta=" at: $(json_delta "$acopy" "$p")"
        check identity identity FAIL "seeded:$(rel "$p")" "content changed (sha A=$(sha_of A "$p" | cut -c1-12) C=$(sha_of C "$p" | cut -c1-12))$delta"
    elif [ "$ma" != "$mc" ]; then
        check identity identity FAIL "seeded:$(rel "$p")" "type/mode/target changed ($(printf '%s' "$ma" | tr '\t' ' ') -> $(printf '%s' "$mc" | tr '\t' ' '))"
    else
        check identity identity PASS "seeded:$(rel "$p")" "bytes, mode and target equal to A"
    fi
done <"$D/seeded.list"

jseed() { jq -c "$1" "$SEEDS"; }
# shellcheck disable=SC2317,SC2329 # invoked through ok()
jeq() { [ -f "$S" ] && [ "$(jq -c "$1" "$S" 2>/dev/null)" = "$(jseed "$1")" ]; }
ok semantic too-much context7-enabled 'enabledPlugins["context7@claude-plugins-official"] is not true' \
    jq -e '.enabledPlugins["context7@claude-plugins-official"] == true' "$S"
ok semantic too-much my-tool-enabled 'enabledPlugins["my-tool@my-market"] is not true' \
    jq -e '.enabledPlugins["my-tool@my-market"] == true' "$S"
ok semantic too-much user-statusline "statusLine is $(jq -c '.statusLine // "absent"' "$S" 2>/dev/null)" jeq '.statusLine'
SLP="$D/statusline-probe.txt"
if [ -f "$SLP" ]; then
    SLP_RC=$(sed -n '1s/^RC=//p' "$SLP")
    SLP_BODY=$(tail -n +2 "$SLP")
    if [ "$SLP_RC" = 0 ] && [ -z "$SLP_BODY" ]; then
        check semantic too-much PASS statusline-silent-after-clone-gone "ok"
    else
        check semantic too-much FAIL statusline-silent-after-clone-gone "rc=$SLP_RC output=$(printf '%s' "$SLP_BODY" | head -c 200)"
    fi
else
    check precondition precondition SKIP statusline-silent-after-clone-gone "no statusline-probe.txt this run (only --clone-gone runs the probe)"
fi
ok semantic too-much handover-dir "env.HANDOVER_DIR is $(jq -c '.env.HANDOVER_DIR // "absent"' "$S" 2>/dev/null)" jeq '.env.HANDOVER_DIR'
ok semantic too-much user-mcp 'mcpServers["my-mcp"] differs from the seed' jeq '.mcpServers["my-mcp"]'
ok semantic too-much user-marketplaces 'extraKnownMarketplaces lost or changed a seeded entry' \
    jeq '.extraKnownMarketplaces | {"claude-plugins-official": .["claude-plugins-official"], "my-market": .["my-market"]}'
user_hook=$(jseed '.hooks.PreToolUse[0].hooks[0].command')
ok semantic too-much user-pretooluse-hook 'the seeded PreToolUse Bash hook is gone' \
    jq -e --argjson c "$user_hook" '[.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[]?.command] | index($c) != null' "$S"
HUD="$H/.claude/plugins/claude-hud/config.json"
if [ -f "$HUD" ]; then
    ok semantic too-much hud-config 'customLineCommand differs from the seed' \
        test "$(jq -c .customLineCommand "$HUD" 2>/dev/null)" = "$(jq -c .customLineCommand "$ST/hud-config.json")"
else
    check semantic too-much FAIL hud-config "$(rel "$HUD") is gone"
fi
WT="$H/proj/scripts/worktree.sh"
wt_sha=$( [ -f "$WT" ] && sha256sum "$WT" | cut -d' ' -f1 )
ok semantic too-much worktree-sh "sha is ${wt_sha:-absent}, seeded $(cut -c1-12 "$ST/worktree.sha")" test "$wt_sha" = "$(cat "$ST/worktree.sha")"
ok semantic too-much claude-md-user-content 'the user text of ~/.claude/CLAUDE.md is gone' \
    grep -q "Nothing after this is himmel's" "$H/.claude/CLAUDE.md"
ok semantic too-much trust-entry-other-project 'the trusted ~/other-project entry is gone from ~/.claude.json' \
    jq -e --arg o "$H/other-project" '.projects[$o].hasTrustDialogAccepted == true' "$H/.claude.json"
ok semantic too-much proj-settings-key 'the seeded permission is gone from ~/proj/.claude/settings.json' \
    jq -e '.permissions.allow | index("Bash(make test)") != null' "$H/proj/.claude/settings.json"
if [ "$PURGE" = 1 ] && [ ! -e "$H/.himmel/config.json" ]; then
    check semantic too-much PASS himmel-config-user-value "not compared: config.json removed by --purge-state"
else
    ok semantic too-much himmel-config-user-value 'the user choice luna.cadence.models.harvest="opus" is gone from ~/.himmel/config.json' \
        jq -e '.luna.cadence.models.harvest == "opus"' "$H/.himmel/config.json"
fi

extra_keys() {
    [ -f "$S" ] || return 0
    jq -r --slurpfile s "$SEEDS" "($1 // {} | keys) - (\$s[0] | $1 // {} | keys) | .[]" "$S" 2>/dev/null | tr '\n' ' '
}
if [ -f "$S" ] && jq -e '.env | has("CLAUDE_HUD_ALLOW_EXTRA_CMD")' "$S" >/dev/null 2>&1; then
    check semantic too-little FAIL hud-allow-extra-cmd-removed "env.CLAUDE_HUD_ALLOW_EXTRA_CMD still set ($(jq -c '.env.CLAUDE_HUD_ALLOW_EXTRA_CMD' "$S"))"
else
    check semantic too-little PASS hud-allow-extra-cmd-removed "absent"
fi
for spec in 'top-level-keys:.' 'env-keys:.env' 'plugins:.enabledPlugins' 'marketplaces:.extraKnownMarketplaces' 'mcp:.mcpServers' 'hook-events:.hooks'; do
    name=${spec%%:*} path=${spec#*:}
    left=$(extra_keys "$path")
    [ "$name" != env-keys ] || left=$(printf '%s' "$left" | sed 's/CLAUDE_HUD_ALLOW_EXTRA_CMD //')
    if [ -n "$left" ]; then check semantic too-little FAIL "settings-$name-removed" "left: $left"
    else check semantic too-little PASS "settings-$name-removed" "none beyond the seed"; fi
done
hooks_left=$( [ -f "$S" ] && jq -r --argjson c "$user_hook" '[.hooks[]?[]?.hooks[]?.command | select(. != $c)] | length' "$S" 2>/dev/null )
if [ "${hooks_left:-0}" -gt 0 ]; then check semantic too-little FAIL settings-hook-commands-removed "$hooks_left hook command(s) beyond the seed"
else check semantic too-little PASS settings-hook-commands-removed "none beyond the seed"; fi
B_MARK='<!-- BEGIN HIMMEL:working-principles -->'
n=$(grep -cxF "$B_MARK" "$H/.claude/CLAUDE.md" 2>/dev/null)
if [ "${n:-0}" -le 1 ]; then check semantic too-little PASS working-principles-block-removed "marker lines: ${n:-0} (the seeded fenced one)"
else check semantic too-little FAIL working-principles-block-removed "marker lines: $n (seeded: 1)"; fi

for f in "$S" "$H/.claude.json" "$H/proj/.claude/settings.json" "$HUD"; do
    if [ -f "$f" ]; then ok parse too-much "json:$(rel "$f")" 'does not parse' jq -e . "$f"
    else check parse too-much SKIP "json:$(rel "$f")" "absent (reported above)"; fi
done
for f in "$H"/proj/scripts/*.sh "$H"/proj/scripts/hooks/*.sh "$H/.bashrc"; do
    [ -f "$f" ] || continue
    ok parse too-much "bash-n:$(rel "$f")" 'bash -n fails' bash -n "$f"
done
if ! command -v systemd-analyze >/dev/null 2>&1; then
    check parse too-much SKIP unit:mine.service "no systemd-analyze"
elif ! systemctl --user show-environment >/dev/null 2>&1; then
    check parse too-much SKIP unit:mine.service "no systemd --user manager"
else
    ok parse too-much unit:mine.service 'systemd-analyze verify fails' systemd-analyze --user verify "$H/.config/systemd/user/mine.service"
fi

ok execute too-much worktree-version "does not print USER-WORKTREE-v1" \
    bash -c '[ "$("$1" --version)" = USER-WORKTREE-v1 ]' _ "$WT"
pc_out=$(git -C "$H/proj" -c user.name=rt -c user.email=rt@invalid commit --allow-empty -qm 'rt probe' 2>&1); pc_rc=$?
if [ "$pc_rc" -eq 0 ] && printf '%s' "$pc_out" | grep -q USER-PRECOMMIT; then
    check execute too-much PASS user-pre-commit "ran and exited 0"
else
    check execute too-much FAIL user-pre-commit "rc=$pc_rc out=$(printf '%s' "$pc_out" | head -c 160 | tr '\n' ' ')"
fi
ok execute too-much login-shell-myfn "myfn is not defined in a login shell" bash -lc 'type myfn'

mt=$(bash -lc 'command -v mytool' 2>/dev/null)
ok path too-much mytool-resolves "command -v mytool = '${mt:-none}'" test "$mt" = "$H/.local/bin/mytool"
hc=$(bash -lc 'command -v himmelctl' 2>/dev/null)
ok path too-little himmelctl-gone "command -v himmelctl = '$hc'" test -z "$hc"
ok removal too-little launcher-removed "$(rel "$H/.local/bin/himmelctl") present" test ! -e "$H/.local/bin/himmelctl"
ok removal too-little claude-himmel-dir-removed "$(rel "$H/.claude/himmel") present" test ! -e "$H/.claude/himmel"
cron_now=$(crontab -l 2>/dev/null)
cron_extra=$(printf '%s\n' "$cron_now" | grep -vxF -f "$ST/crontab.txt" | grep -v '^$')
if [ -n "$cron_extra" ]; then
    check removal too-little FAIL cadence-crontab-removed "$(printf '%s\n' "$cron_extra" | wc -l) line(s) left: $(printf '%s' "$cron_extra" | head -c 200 | tr '\n' '|')"
else
    check removal too-little PASS cadence-crontab-removed "no line beyond the seed"
fi
if printf '%s\n' "$cron_now" | grep -qxF -f "$ST/crontab.txt"; then check path too-much PASS user-crontab "seeded line present"
else check path too-much FAIL user-crontab "the seeded crontab line is gone"; fi
en=$(systemctl --user is-enabled mine.service 2>/dev/null)
ok path too-much mine-service-enabled "is-enabled '$en', seeded '$(cat "$ST/mine-enabled.txt")'" test "$en" = "$(cat "$ST/mine-enabled.txt")"
units_left=$(awk -F'\t' -v u="$H/.config/systemd/user/" 'NR == FNR { a[$4] = 1; next } ($1 == "f" || $1 == "l") && index($4, u) == 1 && !($4 in a) { printf "%s ", $4 }' \
    "$INV/inv-A/home.meta" "$INV/inv-C/home.meta")
if [ -n "$units_left" ]; then check removal too-little FAIL user-units-removed "left: $units_left"
else check removal too-little PASS user-units-removed "nothing new since A"; fi

while IFS= read -r p; do
    [ -n "$p" ] || continue
    mc=$(meta_of C "$p")
    if [ "$PURGE" = 1 ]; then
        if [ -z "$mc" ]; then check state too-little PASS "state-purged:$(rel "$p")" "gone"
        else check state too-little FAIL "state-purged:$(rel "$p")" "still present after --purge-state"; fi
    elif [ -z "$mc" ]; then
        check state too-much FAIL "state-kept:$(rel "$p")" "removed by a plain uninstall (present at A)"
    elif [ "$(sha_of A "$p")" != "$(sha_of C "$p")" ]; then
        check state too-much FAIL "state-kept:$(rel "$p")" "content changed (sha A=$(sha_of A "$p" | cut -c1-12) C=$(sha_of C "$p" | cut -c1-12))"
    else
        check state too-much PASS "state-kept:$(rel "$p")" "kept, equal to A"
    fi
done <"$D/state.list"

if [ "$PROFILE" = all ]; then
    for b in qmd graphify; do
        ok stub too-much "user-stub-$b-survives" "$(rel "$H/.local/bin/$b") is gone or not executable" test -x "$H/.local/bin/$b"
    done
    CB="$D/crontab-B.txt"
    missing=""
    for fam in Pipeline Qmd; do
        [ -f "$CB" ] && grep -q "# HIMMEL-$fam" "$CB" || missing="$missing $fam"
    done
    if [ -z "$missing" ]; then
        check precondition precondition PASS cadence-crontab-armed-at-B "a HIMMEL-{Pipeline,Qmd}* line is armed after install"
    else
        check precondition precondition FAIL cadence-crontab-armed-at-B "no armed line for:$missing (crontab-B.txt $([ -f "$CB" ] && echo "read" || echo absent)): cadence-crontab-removed cannot observe a leftover"
    fi
fi

allow="^($H/\\.npm/_cacache|$H/\\.npm/_logs|$H/\\.npm/_update-notifier-last-checked|$H/\\.cache/node-gyp|$H/\\.bun/install/cache|$H/\\.claude/plugins/cache|$H/\\.cache/qmd|$H/proj/scripts/guardrails|$H/proj/scripts/lib|$H/\\.codex|$H/\\.local/share/himmel|$H/\\.cache/uv|$H/\\.cache/pre-commit|$H/\\.local/share/uv|$H/\\.local/state/gh"
[ "$PURGE" = 1 ] || allow="$allow|$H/\\.himmel/provenance(\\.jsonl)?|$H/\\.himmel/uninstall|$H/\\.himmel/provenance-backups"
parents=""
if [ "$QMD" = 1 ]; then
    fork="$H/.himmel/qmd-fork" link="$H/.bun/install/global/node_modules/@tobilu/qmd"
    if [ "$PURGE" != 1 ] || grep -qF -- "kept: $fork (" "$D/uninstall.log" 2>/dev/null; then allow="$allow|$H/\\.himmel/qmd-fork"; fi
    if [ "$PURGE" != 1 ] || { grep -qF -- "kept: $fork (" "$D/uninstall.log" && grep -qF -- "kept: $link (" "$D/uninstall.log" \
        && awk -F'\t' -v p="$link" -v t="$fork" '$1 == "l" && $4 == p && ($5 == t || $5 == t "/") { found = 1 } END { exit !found }' "$INV/inv-C/home.meta"; } 2>/dev/null; then
        allow="$allow|$H/\\.bun/install/global/node_modules/@tobilu/qmd"
        dir="$link"
        while [ "$PURGE" = 1 ] && [ "${dir%/*}" != "$H" ]; do
            child="$dir" dir="${dir%/*}"
            awk -F'\t' -v d="$dir/" -v c="$child" 'index($4, d) == 1 && $4 != c && index($4, c "/") != 1 { more = 1 } END { exit more }' "$INV/inv-C/home.meta" || break
            parents="$parents|${dir//./\\.}"
        done
    fi
fi
[ "$PROFILE" = all ] && allow="$allow|$H/luna"
for m in $MKT_PRE_A; do allow="$allow|$MK/${m//./\\.}"; done
allow="$allow)(/|\$)"
allow="$allow|^($H/\\.local/share|$H/\\.local/state|$H/\\.config/git|$H/\\.config/git/ignore)\$"
[ "$PURGE" = 1 ] || allow="$allow|^$H/\\.himmel/(himmel\\.conf|state|state/cadence-alert-sent|state/cadence-alert-sent\\.locks(/[A-Za-z0-9_-]+)?|state/cadence-alert-send-failed|state/cadence-alerts\\.log|state/config-audit|state/config-audit/audit\\.jsonl|state/doctor-cadence|state/doctor-cadence/counts|state/doctor-cadence/last\\.tsv|state/settings-history\\.jsonl(\\.1)?)\$"
allow="$allow|^$H/\\.local/bin/graphify(-mcp)?\$"
[ "$PURGE" = 1 ] || allow="$allow|^$H/\\.config/qmd(/index\\.yml|/index\\.yml\\.lock\\.sqlite)?\$"
[ "$QMD" != 1 ] || [ "$PURGE" = 1 ] || allow="$allow|^$H/\\.bun(/install(/global(/node_modules(/@tobilu)?)?)?)?\$"
allow="$allow|^($H/\\.claude\\.json\\.lock|$H/\\.claude/backups|$H/\\.claude/backups/\\.claude\\.json\\.backup\\.[0-9]+|$PL/\\.last_inuse_sweep|$PL/known_marketplaces\\.json|$PL/installed_plugins\\.json)\$"
[ "$PURGE" = 1 ] || [ "$UPDATE" != 1 ] || allow="$allow|^($H/\\.himmel/logs|$H/\\.himmel/logs/himmel-update-([0-9]{8}-[0-9]{6}(-[0-9]+)?|latest)\\.log)\$"
after="$allow"
[ -z "$parents" ] || after="$allow|^(${parents#|})\$"
paths() {
    case "$3" in
        new|gone)
            awk -F'\t' 'NR == FNR { seen[$4] = 1; next } !($4 in seen) { print $4 }' \
                "$INV/inv-$([ "$3" = new ] && echo "$1" || echo "$2")/home.meta" \
                "$INV/inv-$([ "$3" = new ] && echo "$2" || echo "$1")/home.meta" ;;
        changed)
            awk 'NR == FNR { s[substr($0, 67)] = substr($0, 1, 64); next }
                 (substr($0, 67) in s) && s[substr($0, 67)] != substr($0, 1, 64) { print substr($0, 67) }' \
                "$INV/inv-$1/home.sha" "$INV/inv-$2/home.sha" ;;
    esac
}
group() { awk -v h="$H/" '{ r = substr($0, length(h) + 1); n = split(r, a, "/"); k = a[1]; for (i = 2; i <= 3 && i <= n; i++) k = k "/" a[i]; if (!(k in c)) { order[++m] = k; s[k] = $0 } c[k]++ } END { for (i = 1; i <= m; i++) print c[order[i]] "\t~/" order[i] "\t" s[order[i]] }'; }
report_groups() {
    local dir="$1" pre="$2" verb="$3" any=0 cnt key sample all p
    all=$(grep -vE "$after" | grep -vxF -f "$D/seeded.list" -f "$D/state.list")
    while IFS=$'\t' read -r cnt key sample; do
        any=1
        check residue "$dir" FAIL "$pre:$key" "$cnt path(s) $verb, e.g. $(rel "$sample")"
    done < <(printf '%s\n' "$all" | grep . | group)
    while IFS= read -r p; do
        [ -z "$p" ] || printf 'PATH residue %s %s\n' "$pre" "$(rel "$p")"
    done <<<"$all"
    [ "$any" = 1 ] || check residue "$dir" PASS "$pre" "none outside the allowlist"
}
paths A C new | report_groups too-little left "left behind (not at A)"
paths A C gone | report_groups too-much gone "gone (present at A)"
paths A C changed | report_groups too-little changed "changed since A and not restored"
if [ "$SYS" = 1 ]; then
    churn=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d' "$RT_SYS_CHURN_FILE")
    churned() {
        local k="$1" e
        while IFS= read -r e; do
            [ -n "$e" ] || continue
            case "$e" in
                */) case "$k" in "$e"*) return 0 ;; esac ;;
                *) [ "$k" = "$e" ] && return 0 ;;
            esac
        done <<<"$churn"
        return 1
    }
    sec() { awk -v s="$2" '/^## / { on = ($0 == "## " s); next } on && $0 != ""' "$INV/inv-$1/pkgs.txt"; }
    sys_keys() {
        {
            awk -F'\t' '{ print "meta:" $4 "\t" $0 }' "$INV/inv-$1/sys.meta"
            awk '{ print "sha:" substr($0, 67) "\t" $0 }' "$INV/inv-$1/etc.sha"
            sec "$1" dpkg | awk -v u=" ${RT_SYS_UPDATER_PKGS:-} " 'index(u, " " $1 " ") == 0 { print "pkg:" $1 "\t" $0 }'
            sec "$1" "global node_modules" | awk '{ print $0 "\t" $0 }'
            sec "$1" "PATH lookups" | awk '{ print $0 "\t" $0 }'
        } | sort -t$'\t' -k1,1 -u
    }
    for l in A C; do
        [ -s "$INV/inv-$l/sys.meta" ] && [ -s "$INV/inv-$l/etc.sha" ] && [ -n "$(sec "$l" dpkg)" ] \
            || { echo "assert-provenance.sh: the system inventory at $l is incomplete" >&2; exit 2; }
    done
    sys_keys A >"$D/sys-A.tsv"
    sys_keys C >"$D/sys-C.tsv"
    [ -s "$D/sys-A.tsv" ] && [ -s "$D/sys-C.tsv" ] || { echo "assert-provenance.sh: the system inventory at A or C is empty" >&2; exit 2; }
    sys_any=0
    while IFS=$'\t' read -r k dir; do
        churned "$k" && continue
        sys_any=1
        check system "$dir" FAIL "sys:${k#pkg:}" "differs between A and C"
    done < <(awk -F'\t' 'NR == FNR { a[$1] = $0; next } { if (!($1 in a) || a[$1] != $0) print $1 "\ttoo-little"; delete a[$1] } END { for (k in a) print k "\ttoo-much" }' \
        "$D/sys-A.tsv" "$D/sys-C.tsv" | sed -E 's/^(meta|sha)://' | sort -u)
    [ "$sys_any" = 1 ] || check system too-little PASS system "no difference between A and C beyond the churn list"
fi
reg_left=""
while IFS=$'\t' read -r m pre; do
    [ "$pre" = false ] && jq -e --arg m "$m" 'has($m)' "$PL/known_marketplaces.json" >/dev/null 2>&1 && reg_left="$reg_left$m "
done < <(led_units marketplace)
if [ -f "$L" ] && [ -f "$PL/installed_plugins.json" ]; then
    while IFS= read -r u; do reg_left="$reg_left$u "; done < <(jq -rs --slurpfile ip "$PL/installed_plugins.json" '
        (($ip[0].plugins // {}) | if type == "object" then . else {} end) as $P
        | [.[] | select(.kind == "plugin" and .op == "register" and (.unit // "") != "")]
        | group_by([.unit, (.cli_scope // ""), (.project_path // "")]) | .[] | .[0]
        | select(.preexisted == false) | . as $r | ($r.cli_scope // "") as $s
        | select(($P | has($r.unit)) and ($s == "" or ([$P[$r.unit][]?
            | select(.scope == $s and ($s != "project" or (.projectPath // "") == ($r.project_path // "")))] | length > 0)))
        | $r.unit + (if $s == "project" then "(project)" else "" end)' "$L" 2>/dev/null)
fi
if [ -n "$reg_left" ]; then check semantic too-little FAIL cli-registries-clean "left: ${reg_left% }"
else check semantic too-little PASS cli-registries-clean "no marketplace or plugin himmel registered"; fi

if [ -f "$L" ]; then
    check ledger ledger PASS ledger-exists "$(wc -l <"$L") row(s) after install"
    ok ledger ledger ledger-install-begin 'no install-begin row' jq -se 'map(select(.op == "install-begin")) | length > 0' "$L"
    ok ledger ledger ledger-install-end-ok 'no install-end status=ok row' jq -se 'map(select(.op == "install-end" and .status == "ok")) | length > 0' "$L"
    jq -r 'select(.path != null) | .path' "$L" 2>/dev/null | sort -u >"$D/ledger-paths.txt"
    { jq -r 'select(.path != null and .kind == "tree") | .path' "$L" 2>/dev/null
      led_units marketplace | while IFS=$'\t' read -r m _; do
          case "$m" in ''|*[!A-Za-z0-9._-]*) ;; *) printf '%s\n' "$MK/$m" ;; esac
      done; } | sort -u >"$D/ledger-trees.txt"
    snap_check() {
        local row="$1" n=0 bad="" p s k
        while IFS=$'\t' read -r p s k; do
            [ -n "$p" ] || continue
            n=$((n + 1))
            if [ "$s" = null ]; then bad="$bad $(rel "$p")(snap ${k:-absent})"
            elif [ -z "$(meta_of B "$s")" ]; then bad="$bad $(rel "$p")(no snapshot file at B)"
            elif [ "$(sha_of B "$s")" != "$(sha_of B "$p")" ]; then bad="$bad $(rel "$p")(snapshot differs from the installed bytes)"
            fi
        done < <(jq -rs --arg r "$row" '[.[] | select(.manifest_row == $r and .kind == "file" and .class == "code" and (.op == "create" or .op == "replace"))]
            | group_by(.path) | .[] | .[-1] | "\(.path)\t\(.snap // "null")\t\(.snap_skip // "")"' "$L" 2>/dev/null)
        if [ "$n" -eq 0 ]; then check precondition precondition SKIP "ledger-snap-$row" "no class=code file row for $row in the ledger"
        elif [ -z "$bad" ]; then check ledger ledger PASS "ledger-snap-$row" "$n unit(s): the .ours snapshot exists and equals the installed bytes"
        else check ledger ledger FAIL "ledger-snap-$row" "missing or wrong snapshot for:$bad"; fi
    }
    snap_check adopter-scripts
    snap_check hud-config
    block_snap_check() {
        local row="$1" n=0 bad="" p s k ps
        while IFS=$'\t' read -r p s ps k; do
            [ -n "$p" ] || continue
            n=$((n + 1))
            if [ "$s" = null ]; then bad="$bad $(rel "$p")(snap ${k:-absent})"
            elif [ -z "$(meta_of B "$s")" ]; then bad="$bad $(rel "$p")(no snapshot file at B)"
            elif [ "$(sha_of B "$s")" != "$ps" ]; then bad="$bad $(rel "$p")(snapshot differs from the recorded block)"
            fi
        done < <(jq -rs --arg r "$row" '[.[] | select(.manifest_row == $r and .kind == "block" and .op == "insert")]
            | group_by(.path) | .[] | .[-1] | "\(.path)\t\(.snap // "null")\t\(.post.sha // "-")\t\(.snap_skip // "")"' "$L" 2>/dev/null)
        if [ "$n" -eq 0 ]; then check precondition precondition SKIP "ledger-snap-$row" "no block row for $row in the ledger"
        elif [ -z "$bad" ]; then check ledger ledger PASS "ledger-snap-$row" "$n unit(s): the .ours snapshot exists and equals the recorded block"
        else check ledger ledger FAIL "ledger-snap-$row" "missing or wrong snapshot for:$bad"; fi
    }
    block_snap_check user-claude-md
    block_snap_check user-agents-md
    block_snap_check user-gemini-md
else
    check ledger ledger FAIL ledger-exists "no provenance.jsonl after install"
    : >"$D/ledger-paths.txt"
    : >"$D/ledger-trees.txt"
fi
run_state="^$H/(\\.himmel/state/config-audit/(backups|locks)(/|\$)|\\.local/state/himmel(/bus)?\$|proj/\\.git/himmel-install-pending\$|proj/\\.git/info/exclude\$|\\.claude/himmel/state\\.json\$)"
unrec=$( { paths A B new; paths A B changed; } | grep -vE "$allow" | grep -vE "$run_state" | awk -v h="$H/" 'FILENAME == ARGV[1] { if ($0 != "") { p[$0] = 1; x = $0; while (sub(/\/[^\/]*$/, "", x) && x != "" && x "/" != h) a[x] = 1 } next }
    FILENAME == ARGV[2] { if ($0 != "") t[$0] = 1; next }
    { hit = ($0 in p) || ($0 in a) || ($0 in t); x = $0; while (!hit) { sub(/\/[^\/]*$/, "", x); if (x == "" || x "/" == h) break; if (x in t) hit = 1 } if (!hit) print }' "$D/ledger-paths.txt" "$D/ledger-trees.txt" - )
n=$(printf '%s' "$unrec" | grep -c .)
if [ "$n" -eq 0 ]; then check ledger ledger PASS no-unrecorded-write "every write at B has a ledger row"
else check ledger ledger FAIL no-unrecorded-write "$n path(s) written with no ledger row, listed below as PATH ledger"; fi
while IFS= read -r x; do
    [ -z "$x" ] || printf 'PATH ledger no-unrecorded-write %s\n' "$(rel "$x")"
done <<<"$unrec"
exit 0
