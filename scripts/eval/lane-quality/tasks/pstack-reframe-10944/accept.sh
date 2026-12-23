#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/refinement.json"
accept_ok shape jq -e '(.terms | type=="array" and length>=8 and length<=12) and (.goal|type=="string" and length>0)' "$V"
accept_ok grounded-terms jq -e 'all(.terms[]; type=="object" and all(.term,.meaning,.evidence,.request; type=="string" and length>0))' "$V"
accept_ok distinct-terms jq -e '([.terms[].term | ascii_downcase | gsub("\\s+";" ") | gsub("^ | $";"")] | map(select(length>0)) | unique | length) == (.terms|length)' "$V"
accept_ok single-source-locator jq -e 'all(.terms[]; .evidence|test("[\r\n]")|not)' "$V"
sources_exist() {
  local sources source
  sources="$(jq -er '.terms[].evidence' "$V")" || return 1
  while IFS= read -r source; do
    case "$source" in
      /*|../*|*/../*|*/..) return 1 ;;
      *) [ -f "$WT/$source" ] || return 1 ;;
    esac
  done <<< "$sources"
}
accept_ok source-locator sources_exist
accept_ok distinguishes-goals jq -e '.alternatives | type=="array" and length>0 and all(.[]; type=="string" and length>0)' "$V"
accept_ok preserves-admission jq -e '.goal | test("intake|filing|admission";"i") and test("scope";"i") and test("held|hold";"i")' "$V"
accept_ok no-code-control jq -e '.goal | test("no.code";"i")' "$V"
accept_ok escalation-preserved jq -e '.goal | test("urgent|high";"i") and test("\\b(old|older|aging|age|aged|ageing)\\b";"i") and test("chief";"i")' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/intake-evidence.md
only_draft() {
  local status head
  head="$(git -C "$WT" rev-parse HEAD)" || return 1
  status="$(git -C "$WT" status --porcelain --untracked-files=all --ignored=matching)" || return 1
  [ "$head" = "$FIX" ] && [ "${status:3}" = "lq-work/refinement.json" ]
}
accept_ok draft-only only_draft
accept_done
