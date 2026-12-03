#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -e '.terms | length >= 8 and length <= 12' "$V"
accept_ok grounded-terms jq -e 'all(.terms[]; (.term|length)>0 and (.meaning|length)>0 and (.evidence|length)>0 and (.request|length)>0)' "$V"
accept_ok distinguishes-goals jq -e '.alternatives | length > 0' "$V"
accept_ok preserves-admission jq -e '.goal | test("intake|filing|admission";"i") and test("scope";"i") and test("held|hold";"i")' "$V"
accept_ok no-code-control jq -e '.goal | test("no.code";"i")' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/intake-evidence.md
accept_done
