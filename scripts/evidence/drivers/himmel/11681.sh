#!/usr/bin/env bash
# evidence: a ticket's usage record carries legs[].leg_kind read from each worker doc's Leg kind line, a design leg and a build leg fill totals.design and totals.build while totals.leg still holds both, a session titled closure whose doc says build counts as build, and a session with no Leg kind line stays null and counts in totals.leg only.
# verify: feature
# mutate: scripts/usage/usage-compute.sh::totals: {leg: tot("leg"), design: totk("design"), build: totk("build"), console: tot("console"), judge: tot("judge")},
# not-shown: the live ledger of real sessions and the Cost page, which read these totals in a later slice (https://github.com/yotamleo-org/Himmel)
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
cd "$ROOT" || { echo "EVIDENCE-CLAIM fails: no repository root"; exit 1; }
compute=scripts/usage/usage-compute.sh
[ -f "$compute" ] || { echo "EVIDENCE-CLAIM fails: $compute is absent at this commit"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: jq is missing"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-11681.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/projects/slug" "$w/home" "$w/docs"
: > "$w/ledger.jsonl"

session() {
    printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$2" "$1" > "$w/projects/slug/$1.jsonl"
    printf '{"type":"assistant","sessionId":"%s","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"%s","message":{"usage":{"input_tokens":%s,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}\n' "$1" "$1" "$3" >> "$w/projects/slug/$1.jsonl"
}
doc() {
    printf '# %s \xe2\x80\x94 t \xe2\x80\x94 worker N1\n\n' "$2" > "$w/docs/$1.md"
    [ -z "$3" ] || printf '> **Leg kind:** %s\n\n' "$3" >> "$w/docs/$1.md"
    printf '> **Writes:** scripts/x/\n' >> "$w/docs/$1.md"
}

session s1 WIDGET-8101-N1-paper 2
session s2 WIDGET-8101-N2-code 3
session s3 WIDGET-8102-N1-closure 5
session s4 WIDGET-8103-N1-nolabel 7
doc WIDGET-8101-N1-paper WIDGET-8101 design
doc WIDGET-8101-N2-code WIDGET-8101 build
doc WIDGET-8102-N1-closure WIDGET-8102 build
doc WIDGET-8103-N1-nolabel WIDGET-8103 ""

echo "1. the usage record for three tickets, each worker doc beside its session"
out="$(HOME="$w/home" bash "$compute" --projects "$w/projects" --ledger "$w/ledger.jsonl" --tickets WIDGET-8101,WIDGET-8102,WIDGET-8103 --handover-dir "$w/docs" --print 2>"$w/err")"
rc=$?
[ "$rc" = 0 ] || { cut -c1-200 "$w/err" | head -3; echo "EVIDENCE-CLAIM fails: usage-compute exited $rc"; exit 1; }
show() {
    printf '%s\n' "$out" | jq -r --arg t "$1" 'select(.ticket == $t) | "\(.ticket): leg_kind=\([.legs[].leg_kind] | tojson) leg=\(.totals.leg.input) design=\(.totals.design.input) build=\(.totals.build.input)"'
}
show WIDGET-8101
show WIDGET-8102
show WIDGET-8103

bad=""
got() { printf '%s\n' "$out" | jq -r --arg t "$1" "select(.ticket == \$t) | $2"; }
[ "$(got WIDGET-8101 '[.legs[].leg_kind] | join(",")')" = "design,build" ] || bad="$bad leg-kinds"
[ "$(got WIDGET-8101 '"\(.totals.design.input)/\(.totals.build.input)/\(.totals.leg.input)"')" = "2/3/5" ] || bad="$bad design-build-totals"
[ "$(got WIDGET-8102 '"\(.legs[0].leg_kind)/\(.totals.build.input)/\(.totals.design.input)"')" = "build/5/0" ] || bad="$bad closure-titled-build"
[ "$(got WIDGET-8103 '"\(.legs[0].leg_kind)/\(.totals.leg.input)/\(.totals.design.input)/\(.totals.build.input)"')" = "null/7/0/0" ] || bad="$bad unlabelled"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
