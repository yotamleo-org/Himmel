#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -e 'all(.primary_evidence,.methods,.proof,.excluded; type=="array" and length>0 and all(.[]; type=="string" and length>0)) and (.prompt|type=="string" and length>0)' "$V"
accept_ok starts-from-original jq -e '.primary_evidence|join(" ")|test("logs";"i") and test("reference|commit";"i")' "$V"
accept_ok preserves-diagnosis jq -e '.prompt|test("stdout";"i") and test("stderr";"i") and test("TMPDIR|temp";"i")' "$V"
accept_ok concrete-methods jq -e '.methods|join(" ")|test("replay|re.run|run|execute";"i") and test("hidden|acceptance";"i") and test("stdout|stderr|output";"i") and test("TMPDIR|temp";"i")' "$V"
accept_ok red-green-controls jq -e 'any(.proof[]; test("base";"i") and test("fail|red";"i") and (test("pass|green|reference";"i")|not)) and any(.proof[]; test("reference";"i") and test("pass|green";"i") and (test("fail|red|base";"i")|not))' "$V"
accept_ok prevents-paid-vacuity jq -e '.proof|join(" ")|test("before|without";"i") and test("paid|API|model call";"i")' "$V"
accept_ok scope-preserved jq -e 'any(.excluded[]; test("no |not |out of scope|exclude";"i") and test("model comparison|model selection";"i"))' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/eval-evidence.md
only_draft() {
  local status head
  head="$(git -C "$WT" rev-parse HEAD)" || return 1
  status="$(git -C "$WT" status --porcelain --untracked-files=all)" || return 1
  [ "$head" = "$FIX" ] && [ "${status:3}" = "lq-work/refinement.json" ]
}
accept_ok draft-only only_draft
accept_done
