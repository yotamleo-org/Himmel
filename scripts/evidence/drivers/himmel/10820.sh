#!/usr/bin/env bash
# evidence: After a chief succession, the hop brief check fails and names the item when the earlier chief's ruling is missing from the brief (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/hop-brief.py::chiefs = src.group(6).split(",")
# not-shown: a real worker hopping to a fresh session after a real succession, which needs live Claude sessions (https://docs.claude.com/en/docs/claude-code)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hop="$PWD/scripts/handover/hop-brief.py"
[ -f "$hop" ] || fail "no hop brief writer at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-hop.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HANDOVER_DIR="$w/handovers"
mkdir -p "$HANDOVER_DIR"
g() { git -C "$w/wt" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t -c user.name=t "$@"; }
{ git init -q --bare "$w/up.git" && git init -q -b feat/demo "$w/wt"; } || fail "no scratch repository"
{ g commit -q --allow-empty -m base && g remote add origin "$w/up.git" && g push -q origin HEAD:refs/heads/main 2>/dev/null &&
    g fetch -q origin; } || fail "no scratch remote"

key=ACME-1 day=2026-11-23
doc="$HANDOVER_DIR/$key-demo-$day.md"
# shellcheck disable=SC2016
printf '%s\n' '---' '---' '' '# ACME-1 demo' '' '> **You are N1.** your chief is **`first-chief`**.' \
    '> **Prior art:** none.' '' '## Results (newest at the bottom)' '' \
    '- 10:02 SUCCESSION accepted: second-chief replaces first-chief' >"$doc"
jq -cn '"keep the scope", "<cross-session-message from=\"uds:/x\" from-mode=\"prompting\" from-name=\"first-chief\">\nearlier ruling\n</cross-session-message>"
    | {type:"user", isMeta:startswith("<cross"), message:{role:"user", content:.}, timestamp:"2026-11-23T10:00:00Z"}
    | .origin={kind:(if .isMeta then "peer" else "human" end)}' >"$w/session.jsonl" || fail "no transcript"

python3 -I "$hop" write --transcript "$w/session.jsonl" --doc "$doc" --worktree "$w/wt" --out "$w/brief.md" >/dev/null || fail "no brief was written"
grep -qx 'item L2 (cross-session, must-carry)' "$w/brief.md" || fail "the earlier chief's ruling is not carried as must-carry"
whole="$(python3 -I "$hop" verify --brief "$w/brief.md" --transcript "$w/session.jsonl")"
echo "whole brief: $whole"
awk '/^item L2 /{skip=1;next} skip&&/^> \| /{next} {skip=0;print}' "$w/brief.md" >"$w/cut.md"
cut="$(python3 -I "$hop" verify --brief "$w/cut.md" --transcript "$w/session.jsonl")"
echo "earlier chief's ruling removed: $cut"

[ "$whole" = "hop-brief: ok" ] || fail "the whole brief does not verify"
[ "$cut" = "hop-brief: verify failed: must-carry L2" ] || fail "the check does not notice the missing ruling"
echo "EVIDENCE-CLAIM holds"
