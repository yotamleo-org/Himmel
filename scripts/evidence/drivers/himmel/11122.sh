#!/usr/bin/env bash
# evidence: a thread with no worktree path lists the process ids of its resumed Claude session and of its Antigravity server in scripts/t3/thread-list.sh, both matched through the T3 database's native ids
# verify: fix
# mutate: scripts/t3/thread-list.sh::--session-id --resume)"
# not-shown: a live T3 server and database; a fake process tree, a stub CLI and a two-table SQLite fixture stand in (https://github.com/pingdotgg/t3code)
set -u

fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail " no checkout"
command -v sqlite3 >/dev/null 2>&1 || { echo "setup: no sqlite3"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-11122.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkproc() {
    mkdir -p "$w/proc/$1"
    echo "$1 ($2) S $3 $1 $1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $1 0" > "$w/proc/$1/stat"
    ln -s /elsewhere "$w/proc/$1/cwd"
}
mkdir -p "$w/proc/sys/kernel/random" "$w/userdata/provider-processes"
echo boot-1 > "$w/proc/sys/kernel/random/boot_id"
printf '{"version":1,"pid":%s}\n' "$$" > "$w/userdata/server-runtime.json"
ra="0000000a-1111-4222-8333-444455556666"
rb="0000000b-1111-4222-8333-444455556666"
mkproc 100 t3code 1
mkproc 200 claude 100
mkproc 300 agy 100
printf 'claude\0--resume=%s\0' "$ra" > "$w/proc/200/cmdline"
printf 'conversation %s\n' "$rb" > "$w/agy.log"
printf 'agy\0--log-file\0%s\0' "$w/agy.log" > "$w/proc/300/cmdline"
echo '{"version":1,"owner":{"pid":100,"startTime":"boot-1:100"},"processes":[{"pid":200,"startTime":"boot-1:200"}]}' > "$w/userdata/provider-processes/a.json"
sqlite3 "$w/userdata/statev2.sqlite" "
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
INSERT INTO orchestration_v2_projection_threads VALUES ('t-claude', '{}'), ('t-agy', '{}');
INSERT INTO orchestration_v2_projection_provider_threads VALUES
 ('1', 't-claude', '{\"nativeThreadRef\":{\"nativeId\":\"$ra\"}}'),
 ('2', 't-agy', '{\"nativeThreadRef\":{\"nativeId\":\"$rb\"}}');" || { echo "setup: no database"; exit 2; }
printf '#!/usr/bin/env bash\necho %s\n' "'[{\"threadId\":\"t-claude\"},{\"threadId\":\"t-agy\"}]'" > "$w/t3"
chmod +x "$w/t3"

out="$(HOME="$w" T3_SEND_BIN="$w/t3" T3_SEND_PROJECT="$w" T3_USERDATA="$w/userdata" T3_PROC="$w/proc" bash scripts/t3/thread-list.sh)" || fail " the listing failed"
got="$(printf '%s' "$out" | jq -c '[.threads[] | .pids]')"
echo "pids per thread (resumed Claude, Antigravity): $got, wanted [[200],[300]]"
[ "$got" = "[[200],[300]]" ] || fail " pids missing"
echo "EVIDENCE-CLAIM holds"
