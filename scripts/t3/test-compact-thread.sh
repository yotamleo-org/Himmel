#!/usr/bin/env bash
# Promise: the advisor never posts. It wakes an eligible fleet worker when its waking generation changes: a third compaction, over or under its limit, or work with no context recorded. It answers no-action to a legacy OR-A wake only on an exact match. It reads the table once per mode.
set -uo pipefail
[ "$(uname -s)" = Linux ] || exit 0
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
parent="${HIMMEL_TEST_TMPDIR:-${TMPDIR:-${HOME}/himmel_tmp}}"
mkdir -p "$parent" || exit 1
work="$(mktemp -d "$parent/compact-thread.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
CT="$HERE/compact-thread.sh"
TABLE="$HERE/thread-context-table.sh"
mkdir -p "$work/home/.codex" "$work/t3/userdata" "$work/handover" "$work/bin" "$work/himmel" "$work/other" || exit 1
export HOME="$work/home" XDG_STATE_HOME="$work/state" T3CODE_HOME="$work/t3" HANDOVER_DIR="$work/handover"
export T3_CTX_DB="$work/fixture.db" T3_CTX_CACHE="$work/cache.json" T3_SEND_PROJECT="$work/himmel"
unset T3_CTX_SQLITE3 HIMMEL_T3_CHIEF_TITLES COMPACT_THREAD_TABLE HIMMEL_CONFIG_DIR
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls.log"\n' "$work" > "$work/bin/t3" || exit 1
chmod +x "$work/bin/t3" || exit 1
export PATH="$work/bin:$PATH" T3_SEND_BIN="$work/bin/t3"
printf '{"providerInstances":{"codex_worker":{"driver":"codex"}}}\n' > "$T3CODE_HOME/userdata/settings.json" || exit 1
printf 'model = "fixture"\n' > "$HOME/.codex/config.toml" || exit 1
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/table-calls"\nexec bash "%s" "$@"\n' "$work" "$TABLE" > "$work/table-wrap" || exit 1
export COMPACT_THREAD_TABLE="$work/table-wrap"

fails=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fails=$((fails + 1)); }
eq() { [ "$2" = "$3" ] || { bad "$1"; printf '  want: %s\n  got:  %s\n' "$2" "$3" >&2; }; }
has() { grep -Fxq -- "$2" <<< "$3" || { bad "$1"; printf '  missing: %s\n  in: %s\n' "$2" "$3" >&2; }; }
lacks() { ! grep -Fq -- "$2" <<< "$3" || { bad "$1"; printf '  unexpected: %s\n  in: %s\n' "$2" "$3" >&2; }; }
sha() { sha256sum "$1" 2> /dev/null | cut -d' ' -f1; }
calls() { if [ -f "$work/table-calls" ]; then wc -l < "$work/table-calls" | tr -d ' '; else echo 0; fi; }

sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT, title TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT, provider_instance_id TEXT, default_provider TEXT, created_at TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT, updated_at TEXT DEFAULT '2026-12-01', thread_id TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT, run_attempt_id TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, provider_thread_id TEXT, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT, provider_instance_id TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT, ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
SQL
sqlite3 "$T3_CTX_DB" "INSERT INTO projection_projects (project_id, workspace_root) VALUES ('project', '$T3_SEND_PROJECT')" || exit 1

add_thread() {
    local id=$1 title=$2 driver=$3 inst=$4 k=$5 reading=$6 runs=$7
    local payload=${8:-'{"modelSelection":{"model":"fixture"}}'} sql="" i
    sql="INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, provider_instance_id, payload_json, thread_id) VALUES ('$id-p1','$driver','$driver','$inst','{}','$id');"
    sql="$sql INSERT INTO orchestration_v2_projection_threads (thread_id, project_id, title, active_provider_thread_id, updated_at, payload_json) VALUES ('$id','project','$title','$id-p1','2026-12-01','$payload');"
    if [ "$reading" != - ]; then
        sql="$sql INSERT INTO orchestration_v2_projection_provider_turns VALUES ('$id-t1','$id-p1',1,'{\"tokenUsage\":{\"usedTokens\":$reading}}',NULL);"
    fi
    for ((i = 1; i <= runs; i++)); do
        sql="$sql INSERT INTO orchestration_v2_projection_runs (run_id, thread_id, ordinal, provider_thread_id, status, payload_json) VALUES ('$id-r$i','$id',$i,'$id-p1','completed','{\"startedAt\":\"2026-12-01T00:00:0${i}Z\"}');"
    done
    sqlite3 "$T3_CTX_DB" "$sql" || exit 1
    set_k "$id" "$k"
}
set_k() {
    local sql="DELETE FROM orchestration_v2_projection_turn_items WHERE provider_thread_id = '$1-p1' AND type = 'compaction';" i
    for ((i = 1; i <= $2; i++)); do
        sql="$sql INSERT INTO orchestration_v2_projection_turn_items VALUES ('$1-c$i','$1',NULL,'$1-p1',$i,'compaction','completed','2026-12-01','{}');"
    done
    sqlite3 "$T3_CTX_DB" "$sql" || exit 1
}
add_thread c1 'ACME-12 cursor worker' cursor cursor 0 - 1
add_thread cl1 'ACME-13 claude worker' claudeAgent claudeAgent 0 - 1
add_thread cx1 'ACME-14 codex worker' codex codex 0 - 1
add_thread ag1 'ACME-15 antigravity worker' antigravity antigravity 0 - 1
add_thread m1 'ACME-16 codex worker' codex codex 0 - 1
sqlite3 "$T3_CTX_DB" "INSERT INTO orchestration_v2_projection_provider_turns VALUES ('m1-t0','m1-p1',0,'{\"tokenUsage\":{\"usedTokens\":100000}}',NULL); INSERT INTO orchestration_v2_projection_provider_turns VALUES ('m1-t2','m1-p1',2,'{}',NULL)" || exit 1
add_thread n1 'ACME-17 idle cursor worker' cursor cursor 0 - 0
add_thread g1 'ACME-18 legacy grok worker' grok grok 0 170000 1
add_thread t3c 'ACME-19 codex worker' codex codex 3 100000 1
add_thread t3cl 'ACME-20 claude worker' claudeAgent claudeAgent 3 - 1
add_thread r3 'Implementation' claudeAgent claudeAgent 3 410000 1
add_thread k2 'ACME-22 codex worker' codex codex 2 100000 1
add_thread o2 'ACME-29 codex worker' codex codex_worker 2 260000 1
add_thread o3 'ACME-30 codex worker' codex codex_worker 3 260000 1
add_thread o4 'ACME-31 codex worker' codex codex 1 100000 1
add_thread a1 'ACME-32 ask thread' codex codex_worker 3 - 1
add_thread s1 'ACME-33 settled worker' codex codex_worker 3 - 1 '{"modelSelection":{"model":"fixture"},"settledAt":"2026-12-02T00:00:00Z"}'
add_thread ar1 'ACME-34 archived worker' codex codex_worker 3 - 1
sqlite3 "$T3_CTX_DB" "UPDATE orchestration_v2_projection_threads SET archived_at = '2026-12-02' WHERE thread_id = 'ar1'" || exit 1
add_thread dup 'ACME-35 duplicated worker' codex codex_worker 3 - 1
add_thread chf 'ACME-40-chief' codex codex 3 - 1
add_thread crd 'ACME-41 fleet coordinator' codex codex 3 - 1
add_thread dsg 'ACME-42 design worker' antigravity antigravity_design 3 - 1
add_thread dfl 'ACME-43 other driver' other other 3 - 1
add_thread cch 'ACME-44-chief' cursor cursor 3 - 1
add_thread dg 'ACME-45 design grok' grok antigravity_design 3 - 1
add_thread u2 'ACME-46 codex worker' codex codex_worker 1 - 1
add_thread nf1 'ACME-47 not in any manifest' codex codex 3 - 1
add_thread cm1 'ACME-50 cursor worker' cursor cursor 0 - 1

doc="$work/himmel/chief.md"
touch "$doc" "$work/other/chief.md" || exit 1
mrow() { printf '{"doc":"%s","label":"%s","lane":"t3","t3_thread":"%s"%s}' "$2" "$1" "$1" "${3:+,$3}"; }
rows="$(mrow t3c ACME-98-ask.md '"t3_kind":"ask"'),"
for spec in c1:ACME-12 cl1:ACME-13 cx1:ACME-14 ag1:ACME-15 m1:ACME-16 n1:ACME-17 g1:ACME-18 t3c:ACME-19 t3cl:ACME-20 \
    r3:ACME-21 k2:ACME-22 o2:ACME-29 o3:ACME-30 o4:ACME-31 s1:ACME-33 ar1:ACME-34 chf:ACME-40 crd:ACME-41 dsg:ACME-42 \
    dfl:ACME-43 cch:ACME-44 dg:ACME-45 u2:ACME-46; do
    rows="$rows$(mrow "${spec%%:*}" "${spec##*:}-${spec%%:*}.md"),"
done
rows="$rows$(mrow a1 ACME-32-a1.md '"t3_kind":"ask"'),$(mrow dup ACME-35-dup.md),$(mrow dup ACME-35-dup2.md)"
printf '{"workers":[%s]}\n' "$rows" > "$work/himmel/chief.fleet.json" || exit 1
printf '{"workers":[%s]}\n' "$(mrow cm1 ACME-50-cm1.md)" > "$work/fleet2.json" || exit 1
cp "$work/himmel/chief.fleet.json" "$work/other/chief.fleet.json" || exit 1

guard_files=("$T3CODE_HOME/userdata/settings.json" "$HOME/.codex/config.toml")
before_guard="$(sha "${guard_files[0]}")$(sha "${guard_files[1]}")"
ct() { bash "$CT" --doc "$doc" "$@" 2> "$work/err"; }
scan() { out="$(ct --scan)"; rc=$?; }
status() { ct --status --thread "$1"; }
reset_state() { rm -rf "$XDG_STATE_HOME"; }
records_file() { local f; for f in "$XDG_STATE_HOME"/himmel/t3-compact/*.tsv; do [ -f "$f" ] && printf '%s' "$f"; done; return 0; }
line() { printf 'WAKE t3-ctx %s %s pth=%s-p1 k=%s action=%s budget_role=%s driver=%s limit=%s' "$1" "$2" "$2" "$3" "$4" "$5" "$6" "$7"; }
L_C1="$(line ACME-12 c1 0 unmeasured grok_worker cursor 180000)"

reset_state
scan
eq 'CT1 scan exits 0' 0 "$rc"
has 'CT1 cursor worker unmeasured' "$L_C1" "$out"
has 'CT1 claudeAgent unmeasured' "$(line ACME-13 cl1 0 unmeasured claude_worker claudeAgent 400000)" "$out"
has 'CT1 codex unmeasured' "$(line ACME-14 cx1 0 unmeasured codex_worker codex 258400)" "$out"
has 'CT1 antigravity unmeasured' "$(line ACME-15 ag1 0 unmeasured antigravity_worker antigravity 500000)" "$out"
has 'CT1 m1 (earlier reading, latest turn without one) unmeasured' "$(line ACME-16 m1 0 unmeasured codex_worker codex 258400)" "$out"
eq 'CT1 no executed run: none' "DECISION n1 pth=n1-p1 k=0 instance=cursor none" "$(status n1)"
eq 'CT1 legacy grok under its limit: none' "DECISION g1 pth=g1-p1 k=0 instance=grok none" "$(status g1)"
lacks 'CT1 n1 and g1 are never woken' ' n1 pth=' "$out"
lacks 'CT1 g1 is never woken' ' g1 pth=' "$out"

EXPECT_T3C='WAKE t3-ctx ACME-19 t3c pth=t3c-p1 k=3 action=handover reason=third-compaction budget_role=codex_worker driver=codex limit=258400'
has 'CT2 codex k=3 under its limit (third-compaction)' "$EXPECT_T3C" "$out"
has 'CT2 claudeAgent k=3 with no reading is R2, not R3' 'WAKE t3-ctx ACME-20 t3cl pth=t3cl-p1 k=3 action=handover reason=third-compaction budget_role=claude_worker driver=claudeAgent limit=400000' "$out"
lacks 'CT2 k=2 under the limit gives no wake' ' k2 pth=' "$out"

has 'CT3 OR-A codex worker o3' 'WAKE t3-ctx ACME-30 o3 pth=o3-p1 k=3 action=handover reason=third-compaction budget_role=codex_worker driver=codex limit=258400' "$out"
legacy="$(bash "$TABLE" --doc "$doc" --over-limit)"
grep -Eq $'\to3\t' <<< "$legacy" || bad 'CT3 --over-limit also lists o3'
grep -Eq $'\to2\t' <<< "$legacy" || bad 'CT3 control: --over-limit lists o2'
lacks 'CT3 control: o2 (k=2) gets no advisor wake' ' o2 pth=' "$out"
has 'CT3 r3 wakes under the doc-name key' 'WAKE t3-ctx ACME-21 r3 pth=r3-p1 k=3 action=handover reason=third-compaction budget_role=claude_worker driver=claudeAgent limit=400000' "$out"
! grep -Eq $'\tr3\t' <<< "$legacy" || bad 'CT3 r3 is not listed by --over-limit (no title ticket)'

eq 'CT4 ask row' 'DECISION a1 pth=a1-p1 k=3 instance=codex_worker none reason=not-eligible' "$(status a1)"
for id in s1 ar1 dup chf crd dfl cch; do
    case "$(status "$id")" in "DECISION $id pth=$id-p1 k=3 instance="*' none reason=not-eligible') ;; *) bad "CT4 $id is not-eligible: $(status "$id")" ;; esac
    lacks "CT4 $id never appears in a scan" " $id pth=" "$out"
done
lacks 'CT4 the ask thread is not in a scan' ' a1 pth=' "$out"
has 'CT4 an Antigravity design thread is eligible' "$(line ACME-42 dsg 3 'handover reason=third-compaction' antigravity_worker antigravity 500000)" "$out"
has 'CT4 a grok design thread is eligible' "$(line ACME-45 dg 3 'handover reason=third-compaction' grok_worker grok 180000)" "$out"

rf="$(records_file)"
has 'CT5 records hold the unmeasured generation' 'c1 c1-p1 0 unmeasured' "$(cat "$rf")"
scan
eq 'CT5 a second scan prints nothing' '' "$out"
sqlite3 "$T3_CTX_DB" "INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, provider_instance_id, payload_json, thread_id) VALUES ('c1-p2','cursor','cursor','cursor','{}','c1'); UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = 'c1-p2' WHERE thread_id = 'c1'; INSERT INTO orchestration_v2_projection_runs (run_id, thread_id, ordinal, provider_thread_id, status, payload_json) VALUES ('c1-r9','c1',9,'c1-p2','completed','{\"startedAt\":\"2026-12-02T00:00:00Z\"}')" || exit 1
scan
eq 'CT5 a rotation wakes again' 'WAKE t3-ctx ACME-12 c1 pth=c1-p2 k=0 action=unmeasured budget_role=grok_worker driver=cursor limit=180000' "$out"
set_k t3c 4
scan
has 'CT5 k 3 to 4 wakes' 'WAKE t3-ctx ACME-19 t3c pth=t3c-p1 k=4 action=handover reason=third-compaction budget_role=codex_worker driver=codex limit=258400' "$out"
set_k t3c 3
scan
has 'CT5 k 4 to 3 wakes' "$EXPECT_T3C" "$out"
set_k o3 2
scan
eq 'CT5 k 3 to 2 is quiet' '' "$out"
set_k o3 3
scan
eq 'CT5 k 2 back to 3 on the same provider thread is quiet' '' "$out"
sqlite3 "$T3_CTX_DB" "UPDATE orchestration_v2_projection_threads SET deleted_at = '2026-12-03' WHERE thread_id = 'c1'" || exit 1
scan
eq 'CT5 a missing row is quiet' '' "$out"
sqlite3 "$T3_CTX_DB" "UPDATE orchestration_v2_projection_threads SET deleted_at = NULL WHERE thread_id = 'c1'" || exit 1
scan
eq 'CT5 the row back unchanged is quiet' '' "$out"
rf="$(records_file)"
want_sha="$(sha "$rf")"
T3_CTX_DB="$work/none.db" bash "$CT" --doc "$doc" --scan > /dev/null 2>&1
eq 'CT5 a failed scan (table exit 3) leaves the file unchanged' "$want_sha" "$(sha "$rf")"
rm -f "$rf"
scan
eq 'CT5 a deleted records file gives one repeat wake' 1 "$(grep -c ' t3c pth=' <<< "$out")"
scan
eq 'CT5 and then nothing' '' "$out"
cp "$work/himmel/chief.fleet.json" "$work/himmel/chief2.fleet.json" || exit 1
touch "$work/himmel/chief2.md" || exit 1
out="$(bash "$CT" --doc "$work/himmel/chief2.md" --scan 2> /dev/null)"
eq 'CT5 a second chief doc wakes once for a live generation' 1 "$(grep -c ' t3c pth=' <<< "$out")"
out="$(bash "$CT" --doc "$work/himmel/chief2.md" --scan 2> /dev/null)"
eq 'CT5 and not again' '' "$out"
eq 'CT5 one records file per chief doc' 2 "$(find "$XDG_STATE_HOME"/himmel/t3-compact -name '*.tsv' | wc -l | tr -d ' ')"

reset_state
touch "$HANDOVER_DIR/.context-defaults-off" || exit 1
n=$(calls)
out="$(bash "$CT" --doc "$doc" --scan 2> /dev/null)"; rc=$?
eq 'CT6 exit 10 with the switch on' 10 "$rc"
eq 'CT6 stdout empty' '' "$out"
eq 'CT6 no table call' "$n" "$(calls)"
[ ! -e "$XDG_STATE_HOME" ] || bad 'CT6 no records file is created'
rm -f "$HANDOVER_DIR/.context-defaults-off"
scan
eq 'CT6 control: the switch off exits 0' 0 "$rc"
has 'CT6 control: the c1 line again (c1 rotated to p2 in CT5)' "${L_C1/c1-p1/c1-p2}" "$out"

PROMPT_D2="Summarize for the same worker to continue. Keep verbatim: the ticket key, the branch, the worktree path, the last pushed HEAD, the newest CHECKPOINT line, the RETASK nonce, the worker doc path, open review findings with their ids, and the remaining steps in order. Keep every operator or chief instruction still in force. Drop tool output, file dumps and superseded plans. After compacting, re-read the worker doc and the chief's latest message before acting."
out="$(bash "$CT" --codex-prompt)"; rc=$?
eq 'CT7 prompt text' "$PROMPT_D2" "$out"
eq 'CT7 exit 0' 0 "$rc"
eq 'CT7 one line' 1 "$(bash "$CT" --codex-prompt | wc -l | tr -d ' ')"
bash "$CT" --codex-prompt --scan > /dev/null 2>&1
eq 'CT7 --codex-prompt takes no other argument' 2 "$?"

reset_state
out="$(bash "$CT" --doc "$doc" --manifest "$work/fleet2.json" --scan 2> /dev/null)"
eq 'CT9 a cursor worker only in --manifest wakes' 'WAKE t3-ctx ACME-50 cm1 pth=cm1-p1 k=0 action=unmeasured budget_role=grok_worker driver=cursor limit=180000' "$out"
eq 'CT9 a thread only in the sibling is absent' 'DECISION t3c absent' "$(bash "$CT" --doc "$doc" --manifest "$work/fleet2.json" --status --thread t3c 2> /dev/null)"

reset_state
rm -f "$work/table-calls"
scan
eq 'CT10 one table call per scan' 1 "$(calls)"
eq 'CT10 the call is --doc <chief> --json' "--doc $doc --json" "$(cat "$work/table-calls")"
status c1 > /dev/null
eq 'CT10 one more per --status' 2 "$(calls)"
eq 'CT10 same selector' "$(sed -n 1p "$work/table-calls")" "$(sed -n 2p "$work/table-calls")"
bash "$CT" --doc "$doc" --manifest "$work/fleet2.json" --status --thread cm1 > /dev/null 2>&1
eq 'CT10 --manifest is passed through' "--doc $doc --manifest $work/fleet2.json --json" "$(sed -n 3p "$work/table-calls")"
reset_state
scan
first="$out"
for id in $(sqlite3 "$T3_CTX_DB" "SELECT thread_id FROM orchestration_v2_projection_threads ORDER BY thread_id"); do
    st="$(status "$id")"
    act="$(sed -E 's/ reason=[a-z-]+$//' <<< "$st" | awk '{print $NF}')"
    w="$(grep -F " $id pth=" <<< "$first" | sed -n 's/.* action=\([a-z]*\).*/\1/p')"
    case "$act" in
        handover | unmeasured) eq "CT10 $id: scan and status agree" "$act" "$w" ;;
        absent) eq "CT10 $id: absent thread is not in a scan" '' "$w" ;;
        *) eq "CT10 $id: none gives no wake" '' "$w" ;;
    esac
done
scan
eq 'CT10 a second scan prints nothing' '' "$out"
eq 'CT10 --status still shows the decision' 'DECISION c1 pth=c1-p2 k=0 instance=cursor unmeasured' "$(status c1)"
sqlite3 "$T3_CTX_DB" "INSERT INTO orchestration_v2_projection_provider_turns VALUES ('c1-t9','c1-p2',1,'{\"tokenUsage\":{\"usedTokens\":1000}}',NULL)" || exit 1
eq 'CT10 a reading arrives: status none' 'DECISION c1 pth=c1-p2 k=0 instance=cursor none' "$(status c1)"
reset_state
scan
lacks 'CT10 a reading arrives: scan has no c1 wake' ' c1 pth=' "$out"

reset_state
scan
rf="$(records_file)"
want_sha="$(sha "$rf")"
out="$(T3_CTX_DB="$work/none.db" bash "$CT" --doc "$doc" --scan 2> /dev/null)"; rc=$?
eq 'CT11 exit 3 from the table' 3 "$rc"
eq 'CT11 nothing printed' '' "$out"
eq 'CT11 records unchanged' "$want_sha" "$(sha "$rf")"
out="$(bash "$CT" --doc "$work/other/chief.md" --scan 2> /dev/null)"; rc=$?
eq 'CT11 exit 4 from the table (off bucket)' 4 "$rc"
eq 'CT11 nothing printed off bucket' '' "$out"
: > "$work/not-a-dir"
XDG_STATE_HOME="$work/not-a-dir" bash "$CT" --doc "$doc" --scan > /dev/null 2>&1
eq 'CT11 an unwritable records file exits 1' 1 "$?"

n=$(calls)
out="$(status zz9)"; rc=$?
eq 'CT12 absent' 'DECISION zz9 absent' "$out"
eq 'CT12 exit 0' 0 "$rc"
eq 'CT12 one table call' "$((n + 1))" "$(calls)"
eq 'CT12 a non-fleet T3 thread is the same' 'DECISION nf1 absent' "$(status nf1)"

reset_state
disp() { bash "$CT" --doc "$doc" --disposition --thread "$1" --pth "$2" --instance "$3" 2> /dev/null; }
n=$(calls)
eq 'CT13 exact match' 'DISPOSITION o2 no-action' "$(disp o2 o2-p1 codex_worker)"
eq 'CT13 one table call' "$((n + 1))" "$(calls)"
eq 'CT13 rotated' 'DISPOSITION o2 handover reason=rotated' "$(disp o2 p0 codex_worker)"
eq 'CT13 instance' 'DISPOSITION o2 handover reason=instance' "$(disp o2 o2-p1 codex)"
eq 'CT13 third compaction' 'DISPOSITION o3 handover reason=third-compaction' "$(disp o3 o3-p1 codex_worker)"
eq 'CT13 unaffected-instance worker' 'DISPOSITION o4 handover reason=instance' "$(disp o4 o4-p1 codex_worker)"
eq 'CT13 not-eligible' 'DISPOSITION a1 handover reason=not-eligible' "$(disp a1 a1-p1 codex_worker)"
eq 'CT13 absent' 'DISPOSITION zz9 handover reason=absent' "$(disp zz9 p1 codex_worker)"
eq 'CT13 unmeasured' 'DISPOSITION u2 handover reason=unmeasured' "$(disp u2 u2-p1 codex_worker)"
[ -z "$(records_file)" ] || bad 'CT13 no run writes the records file'
out="$(T3_CTX_DB="$work/none.db" bash "$CT" --doc "$doc" --disposition --thread o2 --pth o2-p1 --instance codex_worker 2> /dev/null)"; rc=$?
eq 'CT13 table exit 3' 3 "$rc"
eq 'CT13 and empty stdout' '' "$out"
out="$(bash "$CT" --doc "$work/other/chief.md" --disposition --thread o2 --pth o2-p1 --instance codex_worker 2> /dev/null)"; rc=$?
eq 'CT13 table exit 4' 4 "$rc"
eq 'CT13 and empty stdout' '' "$out"
touch "$HANDOVER_DIR/.context-defaults-off" || exit 1
n=$(calls)
out="$(disp o2 o2-p1 codex_worker)"; rc=0
bash "$CT" --doc "$doc" --disposition --thread o2 --pth o2-p1 --instance codex_worker > /dev/null 2>&1 || rc=$?
eq 'CT13 the switch: exit 10' 10 "$rc"
eq 'CT13 the switch: empty stdout' '' "$out"
eq 'CT13 the switch: no table call' "$n" "$(calls)"
rm -f "$HANDOVER_DIR/.context-defaults-off"
sqlite3 "$T3_CTX_DB" "INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, provider_instance_id, payload_json, thread_id) VALUES ('o2-p2','codex','codex','codex','{}','o2'); UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = 'o2-p2' WHERE thread_id = 'o2'" || exit 1
eq 'CT13 after o2 rotates to plain codex, the original arguments are rotated' 'DISPOSITION o2 handover reason=rotated' "$(disp o2 o2-p1 codex_worker)"
[ -z "$(records_file)" ] || bad 'CT13 still no records file'

bash "$CT" --scan > /dev/null 2>&1
eq 'usage: --scan without --doc exits 2' 2 "$?"
bash "$CT" --doc "$doc" --status > /dev/null 2>&1
eq 'usage: --status without --thread exits 2' 2 "$?"
bash "$CT" --doc "$doc" --scan --now abc > /dev/null 2>&1
eq 'usage: a non-numeric --now exits 2' 2 "$?"

[ ! -e "$work/calls.log" ] || bad 'CT8 the tripwire t3 was called'
eq 'CT8 settings.json and config.toml keep their sha256' "$before_guard" "$(sha "${guard_files[0]}")$(sha "${guard_files[1]}")"
before_db="$(sha "$T3_CTX_DB")"
reset_state
ct --scan > /dev/null
ct --status --thread c1 > /dev/null
disp o2 o2-p1 codex_worker > /dev/null
eq 'CT8 the database keeps its sha256 across scan, status and disposition' "$before_db" "$(sha "$T3_CTX_DB")"
[ ! -e "$work/calls.log" ] || bad 'CT8 the tripwire t3 was called (after the last rows)'

[ "$fails" -eq 0 ] || { printf '%s checks failed\n' "$fails" >&2; exit 1; }
echo "test-compact-thread: ok"
