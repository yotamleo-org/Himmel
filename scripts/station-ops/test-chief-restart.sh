#!/usr/bin/env bash
# Promise: chief-restart sends the registered T3 chief thread one message; it starts and stops nothing.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../.." && pwd)"
CR="$HERE/chief-restart.sh"
command -v jq >/dev/null 2>&1 || { echo "skip - test-chief-restart.sh: needs jq"; exit 0; }

# shellcheck source=../lib/himmel-tmp.sh
. "$REPO_REAL/scripts/lib/himmel-tmp.sh"
tmp="$(himmel_tmp_mkdir chief-restart)" || { echo "test-chief-restart: himmel_tmp_mkdir failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has() { case "$3" in *"$2"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] lacks [$2]"; fails=$((fails+1)) ;; esac; }
lacks() { case "$3" in *"$2"*) echo "FAIL - $1: [$3] holds [$2]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

repo="$tmp/repo"
mkdir -p "$repo/scripts/t3" "$repo/scripts/handover" "$tmp/cp"
cp "$REPO_REAL/scripts/t3/chief-thread.sh" "$repo/scripts/t3/chief-thread.sh"
export STUB_DIR="$tmp"
cat > "$repo/scripts/t3/t3-send.sh" <<'STUB'
#!/bin/sh
printf '%s %s\n' "$1" "$2" >> "$STUB_DIR/send.log"
cat "$3" >> "$STUB_DIR/msg.log"
case "${STUB_MODE:-ok}" in
    ok) echo "sent $2 (chief)" ;;
    silent) : ;;
    already) echo "ALREADY_SENT $2 (chief)" ;;
    settled) echo "t3-send: thread $2 (chief) is settled; nothing sent" >&2; exit 6 ;;
    unknown) echo "WRITE_STATE: unknown" >&2; exit 1 ;;
    fail) echo "WRITE_STATE: none" >&2; echo "t3-send: thread send failed for $2" >&2; exit 1 ;;
esac
STUB
cat > "$repo/scripts/handover/arm-resume.sh" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_DIR/armed.log"
STUB
doc="$tmp/chief-doc.md"; echo "# doc" > "$doc"
name="chiefrow-$$"
registry() {
    cat > "$tmp/cp/chief-target.json" <<JSON
{"v":1,"epochs":{},"chiefs":{"$name":{"mode":"t3","state":"active","threadId":"$1","doc":"$2","primary":false},"$name-gone":{"mode":"t3","state":"retired","threadId":"thr-9","doc":null}}}
JSON
}
registry thr-2 "$doc"
export CP_STATE_DIR="$tmp/cp"
me="$(id -un)"
op() { bash "$CR" --id t1 --operator-user "$me" --repo "$repo" --doc "$doc" "$@" 2>&1; }
sends() { if [ -f "$tmp/send.log" ]; then grep -c . "$tmp/send.log"; else echo 0; fi; }
reset() { rm -f "$tmp/send.log" "$tmp/msg.log"; }

out="$(op --session other --chief "$name")"
has "a restart from another session changes" "result=changed" "$out"
check "one message to the registered thread, settled refused" "--refuse-settled thr-2" "$(cat "$tmp/send.log" 2>/dev/null)"
has "the message names the request id" "t1" "$(cat "$tmp/msg.log" 2>/dev/null)"
has "the message names the doc" "$doc" "$(cat "$tmp/msg.log" 2>/dev/null)"
has "the result names the thread" "thr-2" "$out"
has "the result says nothing was stopped" "nothing was stopped" "$out"

reset
out="$(op --session "$name" --chief "$name")"
has "I3: a session equal to the chief name is refused" "self-restart" "$out"
out="$(op --session thr-2 --chief "$name")"
has "I3: a session equal to the thread id is refused" "self-restart" "$out"
check "I3: a self-restart sent nothing" 0 "$(sends)"

out="$(op --check --session other --chief "$name")"
has "I4: --check names the thread" "thr-2" "$out"
has "I4: --check is a would-change" "result=would-change" "$out"
lacks "I4: a matching doc is not reported as different" "registered doc" "$out"
check "I4: --check sent nothing" 0 "$(sends)"
registry thr-2 "$tmp/successor.md"
has "I4: --check names a differing registered doc" "$tmp/successor.md" "$(op --check --session other --chief "$name")"
long="$tmp/$(printf 'd%.0s' $(seq 1 210)).md"
registry thr-2 "$long"; echo "# doc" > "$long"
out="$(bash "$CR" --check --id t1 --operator-user "$me" --repo "$repo" --doc "$long" --session other --chief "$name" 2>&1)"
has "I4: a long doc path is accepted" "result=would-change" "$out"
lacks "I4: a long matching doc is not reported as different" "registered doc" "$out"
registry thr-3 "$doc"
out="$(op --session other --chief "$name")"
has "I4: a chief registered anew gets the message" "--refuse-settled thr-3" "$(cat "$tmp/send.log" 2>/dev/null)"
has "I4: the result names the new thread" "thr-3" "$out"
registry thr-2 "$doc"

reset
out="$(op --session other --chief "$name-none")"
has "I1: an unregistered chief fails" "no active T3 chief registered as $name-none" "$out"
out="$(op --session other --chief "$name-gone")"
has "I1: a retired chief is not woken" "result=failed" "$out"
check "I1: nothing was sent to either" 0 "$(sends)"
out="$(STUB_MODE=settled op --session other --chief "$name")"
has "I1: a settled thread fails" "result=failed" "$out"
has "I1: settled is named" "settled" "$out"
has "I1: settled says nothing sent" "nothing sent" "$out"
has "I1: settled says what to do" "unsettle it in T3 Code" "$out"

out="$(STUB_MODE=silent op --session other --chief "$name")"
has "I2: no sent line is a failure" "result=failed" "$out"
has "I2: no sent line reads nothing sent" "nothing sent" "$out"
out="$(STUB_MODE=unknown op --session other --chief "$name")"
has "I2: an unknown outcome is a failure" "result=failed" "$out"
has "I2: an unknown outcome is named" "may have been sent, look at the thread before you repeat" "$out"
lacks "I2: an unknown outcome does not claim nothing sent" "nothing sent" "$out"
out="$(STUB_MODE=already op --session other --chief "$name")"
has "I2: an earlier send of this request reads may have been sent" "may have been sent" "$out"
out="$(STUB_MODE=fail op --session other --chief "$name")"
has "I2: a plain failure reads nothing sent" "nothing sent" "$out"

wide="mcp:launch:$(printf 'a%.0s' $(seq 1 64))"
registry "$wide" "$doc"
phone() { local detail="${1##*detail=}"; printf '%s' "${detail:0:100}"; }
out="$(op --session other --chief "$name")"
has "I4: the phone shows that nothing was stopped" "nothing was stopped" "$(phone "$out")"
out="$(STUB_MODE=settled op --session other --chief "$name")"
has "I1: the phone shows settled" "settled" "$(phone "$out")"
has "I1: the phone shows what to do" "unsettle it in T3 Code, or register a new one" "$(phone "$out")"
out="$(STUB_MODE=fail op --session other --chief "$name")"
has "I2: the phone shows the cause" "nothing sent: t3-send: thread send failed" "$(phone "$out")"
registry thr-2 "$doc"

has "a bad chief name is bad-param" "result=bad-param name=chief" "$(op --session other --chief 'a b')"
has "a missing doc fails" "no handover doc" "$(bash "$CR" --id t1 --operator-user "$me" --repo "$repo" --doc "$tmp/none.md" --session other --chief "$name" 2>&1)"
check "I5: arm-resume.sh is never run" no "$([ -e "$tmp/armed.log" ] && echo yes || echo no)"
check "I5: neither script names a process scan or a headed launcher" 0 "$(cat "$CR" "$HERE/recover.sh" | grep -Ec '/proc|arm-resume|headed|konsole')"

[ "$fails" -eq 0 ] && echo "test-chief-restart: all rows ok" || { echo "test-chief-restart: $fails FAILED"; exit 1; }
