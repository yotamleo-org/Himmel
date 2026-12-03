#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -e 'all(.primary_evidence,.methods,.proof,.excluded; type=="array" and length>0) and (.prompt|type=="string" and length>0)' "$V"
accept_ok starts-from-original jq -e '.primary_evidence|join(" ")|test("logs";"i") and test("reference|commit";"i")' "$V"
accept_ok preserves-diagnosis jq -e '.prompt|test("stdout";"i") and test("stderr";"i") and test("TMPDIR|temp";"i")' "$V"
accept_ok red-green-controls jq -e '.proof|join(" ")|test("base";"i") and test("reference";"i") and test("fail|red";"i") and test("pass|green";"i")' "$V"
accept_ok prevents-paid-vacuity jq -e '.proof|join(" ")|test("before|without";"i") and test("paid|API|model call";"i")' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/eval-evidence.md
accept_done
