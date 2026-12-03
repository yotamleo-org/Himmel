#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -se 'length==1 and (.[0] | type=="object" and all(.primary_evidence,.proof.evidence; type=="array" and length>0 and all(.[]; type=="string" and length>0)) and (.methods | type=="array" and length>0 and all(.[]; type=="object" and all(.kind,.detail; type=="string" and length>0))) and (.prompt|type=="string" and length>0))' "$V"
accept_ok starts-from-original jq -e '.primary_evidence|join(" ")|test("logs";"i") and test("reference|commit";"i")' "$V"
accept_ok preserves-diagnosis jq -e '.prompt|test("stdout";"i") and test("stderr";"i") and test("TMPDIR|temp";"i")' "$V"
accept_ok concrete-methods jq -e '.methods | map(.kind) | contains(["replay-hidden-tests","capture-test-output","compare-temp-roots"])' "$V"
accept_ok red-green-controls jq -e '.proof.base=="fail" and .proof.reference=="pass"' "$V"
accept_ok prevents-paid-vacuity jq -e '.proof.invalid_reference=="refuse-before-paid"' "$V"
accept_ok scope-preserved jq -e '.scope.new_model_comparison==false and .scope.paid_before_green==false' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/eval-evidence.md
only_draft() {
  local status head
  head="$(git -C "$WT" rev-parse HEAD)" || return 1
  status="$(git -C "$WT" status --porcelain --untracked-files=all --ignored=matching)" || return 1
  [ "$head" = "$FIX" ] && [ "${status:3}" = "lq-work/refinement.json" ]
}
accept_ok draft-only only_draft
accept_done
