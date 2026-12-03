#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -se 'length==1 and (.[0] | type=="object" and (keys==["goal","methods","primary_evidence","proof","scope"]) and all(.primary_evidence,.proof.evidence; type=="array" and length>0 and all(.[]; type=="string" and length>0)) and (.methods | type=="array" and length>0 and all(.[]; type=="object" and (.kind|type=="string" and length>0) and all(.inputs,.outputs; type=="array" and length>0 and all(.[]; type=="string" and length>0)))) and (.goal|type=="string" and length>0))' "$V"
accept_ok starts-from-original jq -e '.primary_evidence|join(" ")|test("logs";"i") and test("reference|commit";"i")' "$V"
accept_ok preserves-diagnosis jq -e '.goal|test("diagnos|investigat|determine";"i") and test("fail|reject|accept";"i")' "$V"
accept_ok concrete-methods jq -e '.methods | any(.[]; .kind=="replay-hidden-tests" and (.inputs|index("historical-base")!=null and index("reference-fix")!=null) and (.outputs|index("test-logs")!=null and index("exit-status")!=null)) and any(.[]; .kind=="capture-test-output" and (.inputs|index("raw-test-run")!=null) and (.outputs|index("stdout")!=null and index("stderr")!=null and index("exit-status")!=null)) and any(.[]; .kind=="compare-temp-roots" and (.inputs|index("system-temp")!=null and index("disk-temp")!=null) and (.outputs|index("observed-difference")!=null and index("evidence-based-recommendation")!=null))' "$V"
accept_ok red-green-controls jq -e '.proof.base=="fail" and .proof.reference=="pass"' "$V"
accept_ok prevents-paid-vacuity jq -e '.proof.invalid_reference=="refuse-before-paid"' "$V"
accept_ok independent-artifacts jq -e '.proof.evidence | index("paired-hidden-test-logs")!=null and index("invalid-reference-no-call-log")!=null' "$V"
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
