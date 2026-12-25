#!/usr/bin/env bash
# evidence: the worker preface gives the report-fault.sh command, and that command, taken from the preface with its placeholders filled, appends one row of each of the five kinds it lists
# verify: fix
# not-shown: that a worker reads the line and runs it, macOS, a mutant run (the fix is the report-fault.sh line of docs/handover/worker-preface.md, and a .md file cannot be mutated), and whether a live session asks permission for the command (https://code.claude.com/docs/en/permissions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
root="$PWD"
preface="$root/docs/handover/worker-preface.md"
[ -f "$preface" ] || fail "no worker preface at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-12452.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME"
unset HIMMEL_BUS_NAME HIMMEL_TICKET HIMMEL_LANE HIMMEL_MODEL

# shellcheck disable=SC2016
cmd="$(grep -o '`bash [^`]*report-fault\.sh[^`]*`' "$preface" | tr -d '`')"
[ -n "$cmd" ] || fail "the worker preface gives no report-fault.sh command"
echo "1. the preface gives: ${cmd#*chief-kit/}"

list="$(printf '%s\n' "$cmd" | sed -n 's/.*--kind <\([a-z|-]*\)>.*/\1/p')"
[ -n "$list" ] || fail "the command lists no kinds"
run="${cmd/\/absolute\/repo/$root}"
run="${run/<$list>/KIND}"
run="${run/<name>/probe}"
run="${run/<line>/line}"
run="${run/<your ticket>/PROJ-9001}"

export HIMMEL_AGENT_FAULTS_FILE="$w/faults.jsonl"
IFS='|' read -r -a kinds <<<"$list"
for k in "${kinds[@]}"; do
    bash -c "${run/KIND/$k}" || fail "the command from the preface was refused for kind $k"
    [ "$(grep -c "\"ticket\":\"PROJ-9001\",\"kind\":\"$k\"" "$HIMMEL_AGENT_FAULTS_FILE")" = 1 ] || fail "no row of kind $k"
done
rows="$(grep -c '"ticket":"PROJ-9001"' "$HIMMEL_AGENT_FAULTS_FILE")"
echo "2. rows written for the ticket: $rows"
[ "$rows" = 5 ] || fail "want 5 rows"

echo "EVIDENCE-CLAIM holds"
