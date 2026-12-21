#!/usr/bin/env bash
# evidence: ticket-hold.sh --park-worker with a --thread the thread list lacks exits 1 and places no hold and sends nothing, a thread recorded as t3_thread is found with no --thread and sent the stop notice, and a thread the list shows settled still places the hold.
# verify: fix
# mutate: scripts/handover/chief-kit/ticket-hold.sh::[ "$PARK" -eq 1 ] && [ -n "$THREAD" ] && [ "$(t3_thread_state "$THREAD")" = absent ] && typo=1
# not-shown: relay-bind.sh attach writing t3_thread to the worker record, which test-relay-bind.sh covers on a Linux station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13132.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/state/workers" "$w/fx"

cat >"$w/jira.sh" <<'EOS'
#!/usr/bin/env bash
cmd="$1"; key="$2"
case "$cmd" in
    edit) case "$3" in --add-labels) echo held > "$FX/labels.$key" ;; --remove-labels) : > "$FX/labels.$key" ;; esac ;;
    get) lab=$(cat "$FX/labels.$key" 2>/dev/null); printf '{"fields":{"status":{"name":"To Do"},"labels":[%s]}}\n' "${lab:+\"$lab\"}" ;;
esac
EOS
cat >"$w/t3list.sh" <<'EOS'
#!/usr/bin/env bash
printf '{"threads":[%s],"owned":[]}\n' "$(cat "$FX/t3.threads" 2>/dev/null)"
EOS
cat >"$w/t3send.sh" <<'EOS'
#!/usr/bin/env bash
echo "$1 $2" >> "$FX/t3.log"
cat > "$FX/t3.stdin"
EOS
chmod +x "$w/jira.sh" "$w/t3list.sh" "$w/t3send.sh"
export FX="$w/fx" WORKER_SESSION_JIRA_CLI="$w/jira.sh"
export TICKET_HOLD_T3_LIST="$w/t3list.sh" TICKET_HOLD_T3_SEND="$w/t3send.sh"
export TICKET_STATUS_STATE_DIR="$w/state"

bad=""
hold() { bash scripts/handover/chief-kit/ticket-hold.sh EV-4 --reason r --owner op --park-worker "$@" >"$w/out" 2>&1; }
fresh() { rm -rf "$FX"; mkdir -p "$FX"; printf '{"leg":"N9","state":"none","doc":""%s}\n' "${1:+,\"t3_thread\":\"$1\"}" > "$w/state/workers/EV-4.json"; }

echo "1. --thread th-90O1 (a typo) is not in the list; th-9001 is running"
fresh
printf '{"threadId":"th-9001","state":"running"}' > "$FX/t3.threads"
hold --thread th-90O1
rc=$?
echo "exit $rc, label: [$(cat "$FX/labels.EV-4" 2>/dev/null)], sent: [$(cat "$FX/t3.log" 2>/dev/null)]"
[ "$rc" = 1 ] || bad="$bad typo-not-exit-1"
[ -z "$(cat "$FX/labels.EV-4" 2>/dev/null)" ] || bad="$bad typo-hold-placed"
[ ! -s "$FX/t3.log" ] || bad="$bad typo-sent"

echo "2. no --thread: the record names th-9001, which is running"
fresh th-9001
printf '{"threadId":"th-9001","state":"running"}' > "$FX/t3.threads"
hold
rc=$?
echo "exit $rc, label: [$(cat "$FX/labels.EV-4" 2>/dev/null)], sent: [$(cat "$FX/t3.log" 2>/dev/null)]"
[ "$rc" = 0 ] || bad="$bad recorded-not-exit-0"
[ "$(cat "$FX/t3.log" 2>/dev/null)" = "th-9001 -" ] || bad="$bad recorded-not-sent"
[ "$(cat "$FX/labels.EV-4" 2>/dev/null)" = held ] || bad="$bad recorded-no-hold"

echo "3. --thread th-9001 is listed as settled"
fresh
printf '{"threadId":"th-9001","state":"settled"}' > "$FX/t3.threads"
hold --thread th-9001
rc=$?
echo "exit $rc, label: [$(cat "$FX/labels.EV-4" 2>/dev/null)], sent: [$(cat "$FX/t3.log" 2>/dev/null)]"
[ "$rc" = 0 ] || bad="$bad settled-not-exit-0"
[ "$(cat "$FX/labels.EV-4" 2>/dev/null)" = held ] || bad="$bad settled-no-hold"
[ ! -s "$FX/t3.log" ] || bad="$bad settled-sent"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
