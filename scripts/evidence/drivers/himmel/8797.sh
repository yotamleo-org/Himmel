#!/usr/bin/env bash
# evidence: graph-use-report.sh does not count foo.sh -c as a shell invocation, counts zsh -c, ignores unanswered mcp calls even beside unrelated tool results, and reports qmd wrapper_fail.
# verify: fix
# mutate: scripts/eval/worker-digest/graph-use-report.sh::  def lead: "(^|[;&|(\n]|(?<![A-Za-z0-9_.-])(ba|z)?sh\\s+-l?c\\s+[\"'"'"'])\\s*((do|then|else)\\s+)?(\\w+=\\S*\\s+)*(timeout\\s+\\d+\\s+)?(rtk\\s+(proxy\\s+)?)?((ba)?sh\\s+)?(\\S*/)?";
# not-shown: live session journals; synthetic fixture journals stand in here (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
work="$(mktemp -d "${TMPDIR:?}/ev-8797.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
p="$work/claude/projects/-x-himmel"
mkdir -p "$p" || fail "no fixture dir"

cat > "$p/j1.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a1","name":"Bash","input":{"command":"foo.sh -c \"graphify query y\""}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a1","content":"ok"}]}}
JSON
cat > "$p/j2.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"zsh -c 'graphify query z'"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b1","content":"ok"}]}}
JSON
cat > "$p/j3.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c0","name":"Read","input":{"file_path":"x"}},{"type":"tool_use","id":"c1","name":"mcp__graphify__query_graph","input":{}},{"type":"tool_use","id":"c2","name":"mcp__qmd__query","input":{"searches":[]}},{"type":"tool_use","id":"c3","name":"Bash","input":{"command":"bash scripts/lib/qmd-bounded.sh search x"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c0","content":"ok"},{"type":"tool_result","tool_use_id":"c3","is_error":true,"content":"Exit code 1\nfailed"}]}}
JSON

out="$(bash scripts/eval/worker-digest/graph-use-report.sh --days 36500 --root "$work/claude/projects" 2>&1)" || fail "report exited nonzero: $out"
cell() { printf '%s\n' "$out" | awk -F'\t' -v sec="$1" -v colname="$2" '
  /^== / { split($0, a, " "); cur = a[2]; next }
  cur == sec && $1 == "scope" { for (i = 1; i <= NF; i++) if ($i == colname) c = i }
  cur == sec && $1 == "all" && $2 == "claude" && $3 == "main" { print $c }'; }

[ "$(cell graph calls)/$(cell graph query)/$(cell graph with_graph_ok)" = "2/1/1" ] || fail "unexpected graph counts: $(cell graph calls)/$(cell graph query)/$(cell graph with_graph_ok)"
[ "$(cell qmd with_search)/$(cell qmd with_search_ok)/$(cell qmd wrapper_fail)" = "1/0/1" ] || fail "unexpected qmd counts: $(cell qmd with_search)/$(cell qmd with_search_ok)/$(cell qmd wrapper_fail)"
grep -qF "a call with no tool_result, such as a session that ended mid-call, is not answered" <<<"$out" || fail "missing full no-result sentence"
grep -qF "zsh -c" <<<"$out" || fail "missing zsh -c in counted line"
grep -qF "bash -e -c" <<<"$out" || fail "missing bash -e -c in not counted line"
echo "EVIDENCE-CLAIM holds"
