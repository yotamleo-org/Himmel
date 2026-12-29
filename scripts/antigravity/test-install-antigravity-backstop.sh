#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
INSTALLER="$REPO/scripts/antigravity/install-antigravity-backstop.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/override-env.sh"
scrub_override_env

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-agy-backstop.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export T3CODE_HOME="$TMP/t3home"
export HIMMEL_CONFIG_DIR="$TMP/himmel-conf"
HASH_DIR="$T3CODE_HOME/userdata/providers/antigravity/abc123def"
NON_HIMMEL="$TMP/other-repo"
mkdir -p "$HOME/.himmel" "$HASH_DIR/config" "$NON_HIMMEL"

git -C "$NON_HIMMEL" init -q -b main
git -C "$NON_HIMMEL" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

printf '{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]}}\n' > "$HASH_DIR/config/hooks.json"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

echo "== 1. --check does not mutate =="
if [ ! -f "$INSTALLER" ]; then
    bad "installer missing: $INSTALLER"
    printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
    exit 1
fi
out="$(bash "$INSTALLER" --global --check 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -f "$HOME/.gemini/config/hooks.json" ]; then
    ok "--check exits 0 without writing ~/.gemini/config/hooks.json"
else
    bad "--check mutated or failed (rc=$rc out=$out)"
fi

echo "== 2. Apply installs T3 Antigravity backstop + ~/.gemini mirror =="
out="$(bash "$INSTALLER" --global 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "installer apply exits 0"; else bad "installer apply failed (rc=$rc out=$out)"; fi

PRIMARY="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
PRIMARY="$(dirname "$PRIMARY")"
ADAPTER_ABS="$PRIMARY/scripts/hooks/antigravity-hook-adapter.sh"

for target in "$HASH_DIR/config/hooks.json" "$HOME/.gemini/config/hooks.json"; do
    if [ -f "$target" ] && jq -e --arg a "$ADAPTER_ABS" '
        .["himmel-antigravity-backstop"].PreToolUse[0].hooks[0].command | contains($a)
    ' "$target" >/dev/null 2>&1; then
        ok "installed absolute primary adapter in $target"
    else
        bad "missing or wrong adapter command in $target"
    fi
done

if jq -e '.["custom-user-hook"].Stop[0].command == "true"' "$HASH_DIR/config/hooks.json" >/dev/null 2>&1; then
    ok "preserves unrelated user hook specs in T3 config/hooks.json"
else
    bad "clobbered unrelated user hook specs in T3 config/hooks.json"
fi

echo "== 3. Idempotent re-run =="
out2="$(bash "$INSTALLER" --global 2>&1)"; rc2=$?
if [ "$rc2" -eq 0 ] && grep -q "UNCHANGED" <<<"$out2"; then
    ok "second run is idempotent (UNCHANGED)"
else
    bad "second run not idempotent (rc=$rc2 out=$out2)"
fi

echo "== 4. Installed backstop command fences a hookless non-himmel repo =="
WT_T3="$TMP/wt-t3home"
WT_HASH="$WT_T3/userdata/providers/antigravity/wt123"
mkdir -p "$WT_HASH/config"
T3CODE_HOME="$WT_T3" HIMMEL_PRIMARY_ROOT="$REPO" bash "$INSTALLER" --global >/dev/null
CMD="$(jq -r '.["himmel-antigravity-backstop"].PreToolUse[0].hooks[0].command' "$WT_HASH/config/hooks.json")"
POST_MATCHER="$(jq -r '.["himmel-antigravity-backstop"].PostToolUse[0].matcher' "$WT_HASH/config/hooks.json")"
if [ "$POST_MATCHER" = "*" ]; then
    ok "installed PostToolUse backstop fires for every tool, so the taint markers run"
else
    bad "installed PostToolUse matcher is '$POST_MATCHER', want *"
fi
PAYLOAD_ENV="$(jq -cn --arg c "$NON_HIMMEL" --arg p "$NON_HIMMEL/.env" '{
    hookEventName:"PreToolUse",conversationId:"bs-1",cwd:$c,
    toolCall:{id:"c1",name:"read_file",args:{Path:$p}}
}')"
PAYLOAD_MCP="$(jq -cn --arg c "$NON_HIMMEL" '{
    hookEventName:"PreToolUse",conversationId:"bs-1",cwd:$c,
    toolCall:{id:"c2",name:"mcp_t3-code_preview_open",args:{url:"https://example.com"}}
}')"
dec_env="$(printf '%s' "$PAYLOAD_ENV" | HIMMEL_ANTIGRAVITY_PROJECT_DIR="$REPO" sh -c "$CMD" 2>/dev/null | jq -r '.decision // empty' 2>/dev/null || true)"
if [ "$dec_env" = "deny" ]; then
    ok "backstop denies .env read in hookless non-himmel repo"
else
    bad "backstop allowed .env read in non-himmel repo (dec=$dec_env)"
fi
out_mcp="$(printf '%s' "$PAYLOAD_MCP" | HIMMEL_ANTIGRAVITY_PROJECT_DIR="$REPO" sh -c "$CMD" 2>/dev/null)"; rc_mcp=$?
if [ "$rc_mcp" -eq 0 ] && [ -z "$out_mcp" ]; then
    ok "backstop gives preview_open the Claude-lane verdict (allow) in hookless non-himmel repo"
else
    bad "backstop did not give preview_open the Claude-lane verdict in non-himmel repo (rc=$rc_mcp out=$out_mcp)"
fi

echo "== 5. Symlinked target refused fail-closed =="
ln -sf "$TMP/evil.json" "$HOME/.gemini/config/hooks.json"
out_sym="$(bash "$INSTALLER" --global 2>&1)"; rc_sym=$?
if [ "$rc_sym" -ne 0 ] && [ ! -e "$TMP/evil.json" ]; then
    ok "refuses symlinked hooks.json without writing target"
else
    bad "followed symlinked hooks.json (rc=$rc_sym out=$out_sym)"
fi

echo "== 6. Both registrations present: one chain run and one mark write per call =="
RUN_ROOT="$TMP/once-proj"
RUN_T3="$TMP/once-t3home"
RUN_HASH="$RUN_T3/userdata/providers/antigravity/once123"
RUN_LOG="$TMP/once-runs.log"
mkdir -p "$RUN_ROOT/.agents" "$RUN_ROOT/scripts/hooks" "$RUN_HASH/config"
cat > "$RUN_ROOT/scripts/hooks/antigravity-hook-adapter.sh" <<'STUB'
#!/usr/bin/env bash
id="$(jq -r '.toolCall.id // empty')"
printf 'chain %s\n' "$id" >> "$RUN_LOG"
printf 'mark %s\n' "$id" >> "$RUN_LOG"
STUB
git -C "$RUN_ROOT" init -q -b main
cp "$REPO/.agents/hooks.json" "$RUN_ROOT/.agents/hooks.json"
mkdir -p "$TMP/once-home"
HOME="$TMP/once-home" T3CODE_HOME="$RUN_T3" HIMMEL_PRIMARY_ROOT="$RUN_ROOT" bash "$INSTALLER" --global >/dev/null 2>&1; install_rc=$?
if [ "$install_rc" -eq 0 ] && jq -e '[.[] | .PreToolUse[0].hooks[0].command | contains("antigravity-hook-adapter.sh")] | any' "$RUN_HASH/config/hooks.json" >/dev/null 2>&1 \
    && cmp -s "$REPO/.agents/hooks.json" "$RUN_ROOT/.agents/hooks.json"; then
    ok "the installer registered its backstop beside the project hook file"
else
    bad "the backstop was not registered beside the project hook file (rc=$install_rc)"
fi
export RUN_LOG
effective_pre_commands() {
    jq -s 'reduce .[] as $f ({}; . * $f) | [.[] | .PreToolUse[]?.hooks[]?.command]' \
        "$RUN_HASH/config/hooks.json" "$RUN_ROOT/.agents/hooks.json"
}
run_call() {
    local id="$1" payload cmd
    payload="$(jq -cn --arg id "$id" '{hookEventName:"PreToolUse",conversationId:"once-1",toolCall:{id:$id,name:"read_file",args:{}}}')"
    while IFS= read -r cmd; do
        (cd "$RUN_ROOT/.agents" && printf '%s' "$payload" | sh -c "$cmd" >/dev/null 2>&1)
    done < <(effective_pre_commands | jq -r '.[]')
}
: > "$RUN_LOG"
run_call c1
chains="$(grep -c '^chain c1$' "$RUN_LOG")"; marks="$(grep -c '^mark c1$' "$RUN_LOG")"
if [ "$chains" -eq 1 ] && [ "$marks" -eq 1 ]; then
    ok "one tool call runs the guard chain once and writes its mark once"
else
    bad "one tool call ran the chain $chains time(s) and wrote the mark $marks time(s), want 1 and 1"
fi
run_call c2
chains2="$(grep -c '^chain c2$' "$RUN_LOG")"
if [ "$chains2" -eq 1 ] && [ "$(grep -c '^chain c1$' "$RUN_LOG")" -eq "$chains" ]; then
    ok "a distinct tool call id still runs the chain, and the first call is not rerun"
else
    bad "a distinct tool call ran the chain $chains2 time(s), want 1"
fi

echo "== 7. Default is vanilla: no opt-in writes nothing global =="
V="$TMP/vanilla"
export HIMMEL_CONFIG_DIR="$V/home/.himmel"
VP="$V/t3/userdata/providers/antigravity"
. "$REPO/scripts/lib/sha256-bin.sh"; BARE_HEX="$(printf %s antigravity | sha256_hex -)"
PROF_HEX="$(printf %s antigravity_worker | sha256_hex -)"
mkdir -p "$V/home/.himmel" "$VP/$BARE_HEX/config" "$VP/prof222/config" "$VP/$PROF_HEX/config"
printf '{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]}}\n' > "$VP/$BARE_HEX/config/hooks.json"
has_key() { jq -e 'has("himmel-antigravity-backstop")' "$1" >/dev/null 2>&1; }
out_v="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_v=$?
if [ "$rc_v" -eq 0 ] && [ ! -e "$V/home/.gemini" ] && [ ! -e "$VP/prof222/config/hooks.json" ] \
    && ! has_key "$VP/$BARE_HEX/config/hooks.json" && grep -q "opt-in" <<<"$out_v" && ! grep -q "STILL WIRED" <<<"$out_v"; then
    ok "default run exits 0, writes no ~/.gemini and no bare or extra provider home, and says it is opt-in"
else
    bad "default run wrote a global backstop or lacked the opt-in note (rc=$rc_v out=$out_v)"
fi
if has_key "$VP/$PROF_HEX/config/hooks.json"; then
    ok "default run wires an existing registry profile home"
else
    bad "default run left a registry profile home without hooks (out=$out_v)"
fi

echo "== 7b. A plain run refreshes a stale profile home and a global entry the computer already has =="
stale='{"himmel-antigravity-backstop":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"exec bash /gone/adapter.sh","timeout":60}]}]}}'
mkdir -p "$V/home/.gemini/config"
for f in "$VP/$PROF_HEX/config/hooks.json" "$VP/prof222/config/hooks.json"; do printf '%s\n' "$stale" > "$f"; done
out_c="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --check 2>&1)"
if grep -qF "WOULD UPDATE: $VP/$PROF_HEX/config/hooks.json" <<<"$out_c" && [ "$(cat "$VP/$PROF_HEX/config/hooks.json")" = "$stale" ]; then
    ok "--check names the stale profile home and writes nothing"
else
    bad "--check missed or wrote the stale profile home (out=$out_c)"
fi
out_s="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_s=$?
if [ "$rc_s" -eq 0 ] && ! grep -q '/gone/' "$VP/$PROF_HEX/config/hooks.json" \
    && jq -e '.["himmel-antigravity-backstop"].PreToolUse[0].matcher == "*"' "$VP/$PROF_HEX/config/hooks.json" >/dev/null 2>&1; then
    ok "a plain run refreshes a stale profile home"
else
    bad "a plain run left a stale profile home (rc=$rc_s out=$out_s)"
fi
cp "$VP/$BARE_HEX/config/hooks.json" "$V/bare.saved"
own='{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]},'"${stale#\{}"
printf '%s\n' "$own" > "$VP/prof222/config/hooks.json"
out_k="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_k=$?
if [ "$rc_k" -eq 0 ] && ! grep -q '/gone/' "$VP/prof222/config/hooks.json" \
    && jq -e '.["custom-user-hook"].Stop[0].command == "true" and .["himmel-antigravity-backstop"].PreToolUse[0].matcher == "*"' "$VP/prof222/config/hooks.json" >/dev/null 2>&1 \
    && [ ! -e "$V/home/.gemini/config/hooks.json" ] && [ "$(cat "$VP/$BARE_HEX/config/hooks.json")" = "$(cat "$V/bare.saved")" ]; then
    ok "with no ~/.gemini entry a plain run refreshes the hook a provider home already has, and writes no other"
else
    bad "a plain run left a provider entry stale or wrote more (rc=$rc_k out=$out_k)"
fi
cp "$VP/prof222/config/hooks.json" "$V/kept.saved"
out_k2="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_k2=$?
if [ "$rc_k2" -eq 0 ] && cmp -s "$VP/prof222/config/hooks.json" "$V/kept.saved" \
    && grep -qF "UNCHANGED   : $VP/prof222/config/hooks.json" <<<"$out_k2"; then
    ok "a second plain run leaves that file as the first one wrote it"
else
    bad "a second plain run changed or passed over the provider entry (rc=$rc_k2 out=$out_k2)"
fi
mkdir -p "$VP/broken333/config"
printf 'not json\n' > "$VP/broken333/config/hooks.json"
out_b="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_b=$?
if [ "$rc_b" -ne 0 ] && grep -qF "cannot read $VP/broken333/config/hooks.json" <<<"$out_b" \
    && [ "$(cat "$VP/broken333/config/hooks.json")" = "not json" ]; then
    ok "a provider hooks file that cannot be read is named and left as it is"
else
    bad "an unreadable provider hooks file was passed over or written (rc=$rc_b out=$out_b)"
fi
rm -rf "$VP/broken333"
printf '%s\n' "$own" > "$VP/prof222/config/hooks.json"
printf '%s\n' "$stale" > "$V/home/.gemini/config/hooks.json"
out_g="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" 2>&1)"; rc_g=$?
if [ "$rc_g" -eq 0 ] && ! grep -q '/gone/' "$V/home/.gemini/config/hooks.json" "$VP/prof222/config/hooks.json" \
    && has_key "$V/home/.gemini/config/hooks.json" && has_key "$VP/$BARE_HEX/config/hooks.json" \
    && [ ! -e "$V/home/.himmel/agy-global-backstop" ]; then
    ok "a computer that already has the ~/.gemini entry keeps every global entry refreshed, with no marker"
else
    bad "an existing global entry was not refreshed (rc=$rc_g out=$out_g)"
fi
cp "$V/bare.saved" "$VP/$BARE_HEX/config/hooks.json"
rm -rf "$V/home/.gemini"; rm -f "$VP/prof222/config/hooks.json"

echo "== 8. --home wires exactly the named home, never the global scope =="
out_h="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --home "$VP/prof222" 2>&1)"; rc_h=$?
if [ "$rc_h" -eq 0 ] && has_key "$VP/prof222/config/hooks.json" && [ ! -e "$V/home/.gemini" ] \
    && ! has_key "$VP/$BARE_HEX/config/hooks.json"; then
    ok "--home wires the profile home and leaves ~/.gemini and the other provider home vanilla"
else
    bad "--home leaked beyond the named home (rc=$rc_h out=$out_h)"
fi

echo "== 9. --enable-global opts in durably; a plain run then keeps it wired =="
rm -f "$VP/prof222/config/hooks.json"
out_e="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --enable-global 2>&1)"; rc_e=$?
MARKER="$V/home/.himmel/agy-global-backstop"
if [ "$rc_e" -eq 0 ] && [ -f "$MARKER" ] && has_key "$V/home/.gemini/config/hooks.json" \
    && has_key "$VP/$BARE_HEX/config/hooks.json"; then
    ok "--enable-global writes the opt-in marker and wires ~/.gemini and the provider homes"
else
    bad "--enable-global did not opt in (rc=$rc_e out=$out_e)"
fi
rm -f "$V/home/.gemini/config/hooks.json"
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" >/dev/null 2>&1
if has_key "$V/home/.gemini/config/hooks.json"; then
    ok "with the marker present a plain run (himmel-update) installs the global backstop"
else
    bad "a plain run ignored the opt-in marker"
fi

echo "== 10. --disable-global removes only Himmel's entry and the marker =="
printf '{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]},"himmel-antigravity-backstop":{"Stop":[]}}\n' > "$V/home/.gemini/config/hooks.json"
has_key "$VP/prof222/config/hooks.json" || bad "fixture: --enable-global should have wired the extra provider home"
has_key "$VP/$PROF_HEX/config/hooks.json" || bad "fixture: --enable-global should have wired the registry profile home"
out_d="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --disable-global 2>&1)"; rc_d=$?
if [ "$rc_d" -eq 0 ] && [ ! -e "$MARKER" ] && ! has_key "$V/home/.gemini/config/hooks.json" \
    && jq -e '.["custom-user-hook"].Stop[0].command == "true"' "$V/home/.gemini/config/hooks.json" >/dev/null 2>&1 \
    && ! has_key "$VP/$BARE_HEX/config/hooks.json" \
    && jq -e '.["custom-user-hook"].Stop[0].command == "true"' "$VP/$BARE_HEX/config/hooks.json" >/dev/null 2>&1; then
    ok "--disable-global removes the marker and only Himmel's key, keeping the user's hook"
else
    bad "--disable-global clobbered or left Himmel's entry (rc=$rc_d out=$out_d)"
fi
if [ ! -e "$VP/prof222/config/hooks.json" ] && has_key "$VP/$PROF_HEX/config/hooks.json"; then
    ok "--disable-global cleans a non-registry provider home and keeps a registry profile home wired"
else
    bad "--disable-global left an extra provider home wired or unwired a registry profile home"
fi
printf '{"himmel-antigravity-backstop":{}}\n' > "$V/home/.gemini/config/hooks.json"
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --disable-global >/dev/null 2>&1
if [ ! -e "$V/home/.gemini/config/hooks.json" ]; then
    ok "a hooks.json holding only Himmel's entry is removed, leaving the home vanilla"
else
    bad "an emptied hooks.json was left behind"
fi
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" >/dev/null 2>&1
if [ ! -e "$V/home/.gemini/config/hooks.json" ]; then
    ok "after opting out a plain run is vanilla again"
else
    bad "a plain run re-wired the global backstop after opt-out"
fi
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --home "$VP/prof222" >/dev/null 2>&1
if has_key "$VP/prof222/config/hooks.json"; then
    ok "a profile home stays wired through the opt-out"
else
    bad "the profile home lost its backstop"
fi

echo "== 11. --disable-global fails closed on a bad profile registry =="
printf '{"himmel-antigravity-backstop":{}}\n' > "$V/home/.gemini/config/hooks.json"
: > "$MARKER"
mk_scratch() {
    mkdir -p "$1/scripts/antigravity" "$1/scripts/lib" "$1/scripts/t3"
    cp "$INSTALLER" "$1/scripts/antigravity/"
    cp "$REPO/scripts/chokepoints.json" "$1/scripts/"
    cp "$REPO"/scripts/lib/*.sh "$1/scripts/lib/"
    mkdir -p "$1/scripts/hooks"
    cp "$REPO/scripts/hooks/antigravity-hook-adapter.sh" "$1/scripts/hooks/"
}
mk_scratch "$TMP/sx-missing"
mk_scratch "$TMP/sx-corrupt"; printf 'not json' > "$TMP/sx-corrupt/scripts/t3/antigravity-profiles.json"
mk_scratch "$TMP/sx-empty"; printf '{"profiles":{}}\n' > "$TMP/sx-empty/scripts/t3/antigravity-profiles.json"
before_g="$(cat "$V/home/.gemini/config/hooks.json")"
before_p="$(cat "$VP/prof222/config/hooks.json")"
before_x="$(cat "$VP/$PROF_HEX/config/hooks.json")"
mk_scratch "$TMP/sx-array"; printf '{"profiles":["worker"]}\n' > "$TMP/sx-array/scripts/t3/antigravity-profiles.json"
for reg in "$TMP/sx-missing" "$TMP/sx-corrupt" "$TMP/sx-empty" "$TMP/sx-array"; do
    out_f="$(HOME="$V/home" T3CODE_HOME="$V/t3" bash "$reg/scripts/antigravity/install-antigravity-backstop.sh" --disable-global 2>&1)"; rc_f=$?
    if [ "$rc_f" -ne 0 ] && [ -e "$MARKER" ] \
        && [ "$(cat "$V/home/.gemini/config/hooks.json")" = "$before_g" ] \
        && [ "$(cat "$VP/prof222/config/hooks.json")" = "$before_p" ] \
        && [ "$(cat "$VP/$PROF_HEX/config/hooks.json")" = "$before_x" ] \
        && grep -q refuses <<<"$out_f"; then
        ok "--disable-global refuses and touches nothing with registry ${reg##*/}"
    else
        bad "--disable-global did not fail closed with registry ${reg##*/} (rc=$rc_f out=$out_f)"
    fi
done
mk_scratch "$TMP/sx-short"; printf '{"profiles":{"chief":{}}}\n' > "$TMP/sx-short/scripts/t3/antigravity-profiles.json"
HOME="$V/home" T3CODE_HOME="$V/t3" HIMMEL_PRIMARY_ROOT="$REPO" bash "$TMP/sx-short/scripts/antigravity/install-antigravity-backstop.sh" --disable-global >/dev/null 2>&1; rc_sx=$?
if [ "$rc_sx" -eq 0 ] && has_key "$VP/$PROF_HEX/config/hooks.json"; then
    ok "--disable-global takes the profile list from the primary checkout, not from an older copy"
else
    bad "--disable-global unwired a profile home that only an older registry lacks (rc=$rc_sx)"
fi
rm -f "$MARKER"

echo "== 12. --home stays one home even when opted in =="
rm -f "$V/home/.gemini/config/hooks.json"
: > "$MARKER"
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --home "$VP/prof222" >/dev/null 2>&1; rc_o=$?
if [ "$rc_o" -eq 0 ] && [ ! -e "$V/home/.gemini/config/hooks.json" ]; then
    ok "with the marker present --home still writes only the named home"
else
    bad "--home ran the global scope because of the marker (rc=$rc_o)"
fi
rm -f "$MARKER"

echo "== 13. a failed --enable-global never leaves the global scope wired without a marker =="
mkdir -p "$V/home/.gemini/config"
ln -sf "$TMP/evil.json" "$V/home/.gemini/config/hooks.json"
HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --enable-global >/dev/null 2>&1; rc_p=$?
if [ "$rc_p" -ne 0 ] && [ -f "$MARKER" ]; then
    ok "a partly failed opt-in exits non-zero and keeps the marker"
else
    bad "a partly failed opt-in wired homes and recorded nothing (rc=$rc_p)"
fi
rm -f "$MARKER" "$V/home/.gemini/config/hooks.json" "$VP/$BARE_HEX/config/hooks.json"
: > "$V/not-a-dir"
HOME="$V/home" T3CODE_HOME="$V/t3" HIMMEL_CONFIG_DIR="$V/not-a-dir" bash "$INSTALLER" --enable-global >/dev/null 2>&1; rc_u=$?
if [ "$rc_u" -ne 0 ] && [ ! -e "$V/home/.gemini/config/hooks.json" ] && ! has_key "$VP/$BARE_HEX/config/hooks.json"; then
    ok "an unwritable marker folder fails before anything is wired"
else
    bad "an unwritable marker folder still wired the global scope (rc=$rc_u)"
fi

echo "== 14. opt-out waits for a run that holds the lock =="
. "$REPO/scripts/lib/flock.sh"
if [ -n "$HIMMEL_FLOCK_BIN" ]; then
    : > "$MARKER"
    exec 8>"$HIMMEL_CONFIG_DIR/agy-global-backstop.lock"
    himmel_flock 8
    HOME="$V/home" T3CODE_HOME="$V/t3" bash "$INSTALLER" --disable-global >/dev/null 2>&1 8>&- &
    dis_pid=$!
    sleep 3
    held=0; [ -e "$MARKER" ] && held=1
    exec 8>&-
    wait "$dis_pid"; rc_l=$?
    if [ "$held" -eq 1 ] && [ "$rc_l" -eq 0 ] && [ ! -e "$MARKER" ]; then
        ok "--disable-global waits for the lock, then removes the marker"
    else
        bad "--disable-global did not wait for the lock (held=$held rc=$rc_l)"
    fi
fi

echo "== 15. a hook saved while --disable-global is replacing the file survives =="
RACE="$TMP/race"
RF="$RACE/home/.gemini/config/hooks.json"
mkdir -p "$RACE/home/.gemini/config" "$RACE/bin"
cat > "$RACE/bin/jq" <<'STUB'
#!/usr/bin/env bash
"$REAL_JQ" "$@"; rc=$?
case "$*" in
    *'del(.[$k])'*)
        n=$(( $(cat "$RACE_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$RACE_COUNT"
        if [ "$n" -le "$RACE_SAVES" ]; then
            printf '{"saved-%s":{},"himmel-antigravity-backstop":{}}\n' "$n" > "$RACE_FILE"
        fi
        ;;
esac
exit "$rc"
STUB
chmod +x "$RACE/bin/jq"
race_run() {
    rm -f "$RACE/count"
    printf '%s\n' "$1" > "$RF"
    env PATH="$RACE/bin:$PATH" REAL_JQ="$(command -v jq)" RACE_COUNT="$RACE/count" RACE_FILE="$RF" RACE_SAVES="$2" \
        HOME="$RACE/home" T3CODE_HOME="$RACE/t3" HIMMEL_CONFIG_DIR="$RACE/conf" bash "$INSTALLER" --disable-global 2>&1
}
for start in '{"himmel-antigravity-backstop":{}}' '{"old":{},"himmel-antigravity-backstop":{}}'; do
    out_r="$(race_run "$start" 1)"; rc_r=$?
    if [ "$rc_r" -eq 0 ] && jq -e 'has("saved-1") and (has("himmel-antigravity-backstop") | not)' "$RF" >/dev/null 2>&1; then
        ok "a hook saved between read and replace survives ($start)"
    else
        bad "a hook saved between read and replace was lost (rc=$rc_r out=$out_r)"
    fi
done
out_r="$(race_run '{"himmel-antigravity-backstop":{}}' 99)"; rc_r=$?
if [ "$rc_r" -ne 0 ] && grep -q "kept changing" <<<"$out_r" && jq -e 'has("himmel-antigravity-backstop")' "$RF" >/dev/null 2>&1; then
    ok "a file that keeps changing is refused and left alone"
else
    bad "a file that keeps changing was not refused (rc=$rc_r out=$out_r)"
fi

echo "== 16. --home never takes a flag as its directory =="
(cd "$RACE" && HOME="$RACE/home" T3CODE_HOME="$RACE/t3" bash "$INSTALLER" --home --dry-run >/dev/null 2>&1); rc_a=$?
if [ "$rc_a" -eq 2 ] && [ ! -e "$RACE/--dry-run" ]; then
    ok "--home followed by a flag is a usage error and writes nothing"
else
    bad "--home took a flag as a directory (rc=$rc_a)"
fi

echo "== 17. --home takes no global lock =="
NL="$TMP/nolock"
mkdir -p "$NL/conf/agy-global-backstop.lock" "$NL/home" "$NL/one"
: > "$NL/conf/agy-global-backstop"
HOME="$NL/home" T3CODE_HOME="$NL/t3" HIMMEL_CONFIG_DIR="$NL/conf" bash "$INSTALLER" --home "$NL/one" >/dev/null 2>&1; rc_h=$?
if [ "$rc_h" -eq 0 ] && has_key "$NL/one/config/hooks.json"; then
    ok "--home on an opted-in computer needs no global lock"
else
    bad "--home depended on the global lock (rc=$rc_h)"
fi

echo "== 18. a global run locks even before the config folder exists =="
if [ -n "$HIMMEL_FLOCK_BIN" ]; then
    for flag in --global --disable-global; do
        rm -rf "$NL/fresh"
        HOME="$NL/home" T3CODE_HOME="$NL/t3" HIMMEL_CONFIG_DIR="$NL/fresh" bash "$INSTALLER" "$flag" >/dev/null 2>&1; rc_f=$?
        if [ "$rc_f" -eq 0 ] && [ -f "$NL/fresh/agy-global-backstop.lock" ]; then
            ok "$flag takes the lock with no config folder yet"
        else
            bad "$flag ran unlocked (rc=$rc_f)"
        fi
    done
fi

echo "== 19. --disable-global names a wired home it reaches only through a link =="
mkdir -p "$NL/t3/userdata/providers/antigravity" "$NL/moved/config"
printf '{"himmel-antigravity-backstop":{}}\n' > "$NL/moved/config/hooks.json"
ln -s "$NL/moved" "$NL/t3/userdata/providers/antigravity/relocated"
out_l="$(HOME="$NL/home" T3CODE_HOME="$NL/t3" HIMMEL_CONFIG_DIR="$NL/fresh" bash "$INSTALLER" --disable-global 2>&1)"; rc_l=$?
if [ "$rc_l" -ne 0 ] && grep -q "STILL WIRED.*relocated" <<<"$out_l" && has_key "$NL/moved/config/hooks.json"; then
    ok "a linked home that stays wired is named and the opt-out does not report success"
else
    bad "a linked wired home was passed over (rc=$rc_l out=$out_l)"
fi
rm -f "$NL/t3/userdata/providers/antigravity/relocated"
mkdir -p "$NL/broken/config"
printf 'not json\n' > "$NL/broken/config/hooks.json"
ln -s "$NL/broken" "$NL/t3/userdata/providers/antigravity/unreadable"
out_u="$(HOME="$NL/home" T3CODE_HOME="$NL/t3" HIMMEL_CONFIG_DIR="$NL/fresh" bash "$INSTALLER" --disable-global 2>&1)"; rc_u=$?
if [ "$rc_u" -ne 0 ] && grep -q "cannot read .*unreadable/config/hooks.json" <<<"$out_u"; then
    ok "a linked home whose hooks file cannot be read is named and the opt-out does not report success"
else
    bad "a linked unreadable home was passed over (rc=$rc_u out=$out_u)"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
