#!/usr/bin/env bash
# evidence: the registered chief's message reaches a worker thread on a linked computer; another agent's message, a maintainer thread, an unknown thread and a computer that does not answer stay refused
# verify: fix
# mutate: scripts/hooks/t3-maintainer-lib.sh::case "$?" in 0) role=maintainer ;; 1) role=worker ;; esac
# not-shown: a real SSH connection and a real T3 thread (https://github.com/pingdotgg/t3code); a stand-in for ssh runs the question on a second fixture home, the SSH name is given to the guard directly, and the chief is one of a made-up home, thread database and registry
# shellcheck disable=SC1091,SC2015,SC2016
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
broken() { echo "fixture error: $1"; exit 2; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
unset HIMMEL_MAINTAINER_ACTION HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER HIMMEL_GUARD_REFUSALS_LOG T3_THREAD_TOOLS_OK T3M_DB TICKET_STATUS_STATE_DIR
. scripts/lib/prim.sh && . scripts/lib/ticket-status.sh || broken "run this driver from the repository root"
w=$(tmpdir) || broken "no scratch directory"
trap 'rm -rf "$w"' EXIT
command -v setsid >/dev/null 2>&1 && [ -r /proc/self/status ] || broken "needs Linux /proc and setsid"
export HOME="$w/here" T3CODE_HOME="$w/here/.t3"
cp_dir="$(ts_state_dir)/cp"
c="$w/widget/scripts"
hook="$c/hooks/guard-t3-thread-tools.sh"
mkdir -p "$c/hooks" "$c/himmelctl" "$cp_dir" "$w/here/.t3/userdata" "$w/there/.t3/userdata" || broken "folders"
cp -R scripts/lib "$c/lib" && cp -R scripts/himmelctl/lib "$c/himmelctl/lib" && cp -R scripts/harnesses "$c/harnesses" \
    && cp scripts/hooks/guard-t3-thread-tools.sh scripts/hooks/t3-maintainer-lib.sh "$c/hooks/" || broken "copying the guard"
git init -q "$w/widget" && git -C "$w/widget" config remote.origin.url https://github.com/acme/widget.git || broken "git"
cat >> "$c/hooks/t3-maintainer-lib.sh" <<EOF
_t3m_account_home() { printf '%s' "$HOME"; }
_t3m_linked_name() { printf peer; }
_t3m_bin() {
    local d
    [ "\$1" != ssh ] || { printf '%s' "$w/ssh"; return 0; }
    for d in /usr/bin /bin /usr/local/bin; do [ ! -x "\$d/\$1" ] || { printf '%s' "\$d/\$1"; return 0; }; done
    return 1
}
EOF
cat > "$w/ssh" <<'EOF'
#!/usr/bin/env bash
w="${0%/*}"
[ ! -e "$w/silent" ] || exit 255
env -i PATH=/usr/bin:/bin HOME="$w/there" bash -c "${!#}"
EOF
chmod +x "$w/ssh"

there=22222222-2222-4222-8222-222222222222
for side in here there; do
    data="$w/$side/.t3/userdata"
    case "$side" in here) echo 11111111-1111-4111-8111-111111111111 ;; there) echo "$there" ;; esac > "$data/environment-id"
    echo '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent"},"claudeAgent_maintainer-hooks":{"driver":"claudeAgent"}}}' > "$data/settings.json"
    python3 -I - "$data/statev2.sqlite" "$side" <<'EOF' || broken "database"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT)")
if sys.argv[2] == "there":
    con.executemany("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)",
                    [("worker", "claudeAgent", "{}", None), ("maintainer", "claudeAgent_maintainer-hooks", "{}", None)])
else:
    for name in ("chief", "agent"):
        con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", ("T-" + name, "claudeAgent", "{}", "P-" + name))
        con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("P-" + name, json.dumps({"nativeThreadRef": {"nativeId": "S-" + name}})))
con.commit()
EOF
done
jq -n '{v: 1, chiefs: {now: {mode: "t3", state: "active", nwo: "acme/widget", threadId: "T-chief"}}}' > "$cp_dir/chief-target.json" || broken "registry"

cp "$(command -v bash)" "$w/t3code" && cp "$(command -v bash)" "$w/claude" || broken "process copies"
printf '%s\n' "bash '$hook' < '$w/in' > /dev/null 2> '$w/err'; echo \$? > '$w/rc'" > "$w/hook.sh"
printf '%s\n' "'$w/claude' '$w/hook.sh'; :" > "$w/chain.sh"
send() {
    local n=0 rc
    jq -cn --arg s "S-$1" --arg e "$there" --arg t "$2" '{tool_name: "mcp__t3-code__t3_thread_send", session_id: $s, tool_input: {environmentId: $e, threadId: $t, message: "go on"}}' > "$w/in"
    rm -f "$w/rc"
    setsid -f "$w/t3code" "$w/chain.sh" </dev/null >/dev/null 2>&1
    while [ ! -s "$w/rc" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n+1)); done
    rc=$(cat "$w/rc" 2>/dev/null)
    case "$rc" in
        0) answer=allowed ;;
        2) grep -qE 'rule (maintainer-thread|thread-instance-unknown|linked-chief-only)' "$w/err" || broken "another refusal: $(sed -n 1p "$w/err")"; answer=refused ;;
        *) broken "the guard ended with '$rc'" ;;
    esac
    echo "$3 on the linked computer: $answer"
}

send chief worker "The chief's message to a worker thread"; worker=$answer
send agent worker "Another agent's message to a worker thread"; other=$answer
send chief maintainer "The chief's message to a maintainer thread"; maintainer=$answer
send chief nobody "The chief's message to an unknown thread"; unknown=$answer
touch "$w/silent"
send chief worker "The chief's message to a worker thread, with no answer from there,"; silent=$answer
[ "$other" = refused ] || fail "another agent's message reaches a worker thread"
[ "$maintainer" = refused ] || fail "a maintainer thread is reached"
[ "$unknown" = refused ] || fail "an unknown thread is reached"
[ "$silent" = refused ] || fail "a message passes without an answer from the linked computer"
[ "$worker" = allowed ] || fail "a worker thread is not reached"
echo "EVIDENCE-CLAIM holds"
