#!/usr/bin/env bash
# evidence: graph-use-report.sh does not count foo.sh -c or echo sh -c as shell invocations, counts zsh -c, ignores unanswered mcp calls even beside unrelated tool results, and reports qmd wrapper_fail.
# verify: fix
# mutate: scripts/eval/worker-digest/graph-use-report.sh::  def shc: "(^|[;&|(\n])" + pfx + pdir + "(ba|z)?sh\\s+-l?c\\s+";
# not-shown: live session journals; synthetic fixture journals stand in here (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
work="$(mktemp -d "${TMPDIR:?}/ev-8797.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
p1="$work/neg/claude/projects/-x-himmel"
p2="$work/pos/claude/projects/-x-himmel"
p3="$work/mcp/claude/projects/-x-himmel"
mkdir -p "$p1" "$p2" "$p3" || fail "no fixture dirs"

cat > "$p1/j1.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a1","name":"Bash","input":{"command":"foo.sh -c \"graphify query y\""}},{"type":"tool_use","id":"a2","name":"Bash","input":{"command":"echo sh -c 'graphify query y'"}},{"type":"tool_use","id":"a3","name":"Bash","input":{"command":"CMD=\"/bin/sh -c 'graphify query y'\"; printf '%s\\n' \"$CMD\""}},{"type":"tool_use","id":"a4","name":"Bash","input":{"command":"NOTE=\"example | graphify query x\" bash -c 'echo \"$NOTE\"'"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a1","content":"ok"},{"type":"tool_result","tool_use_id":"a2","content":"ok"},{"type":"tool_result","tool_use_id":"a3","content":"ok"},{"type":"tool_result","tool_use_id":"a4","content":"ok"}]}}
JSON
d=/var/cache/worker; cat > "$p2/j2.jsonl" <<JSON
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"zsh -c 'graphify query z'"}},{"type":"tool_use","id":"b2","name":"Bash","input":{"command":"if bash -c 'graphify query x'; then :; fi"}},{"type":"tool_use","id":"b3","name":"Bash","input":{"command":"CACHE_DIR=\"/opt/graph cache\" bash -c 'graphify query x'"}},{"type":"tool_use","id":"b4","name":"Bash","input":{"command":"CACHE_DIR=$d/graphify/long/path graphify query \"ownership\""}},{"type":"tool_use","id":"b5","name":"Bash","input":{"command":"/opt/build=debug/bin/graphify query x"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b1","content":"ok"},{"type":"tool_result","tool_use_id":"b2","content":"ok"},{"type":"tool_result","tool_use_id":"b3","content":"ok"},{"type":"tool_result","tool_use_id":"b4","content":"ok"},{"type":"tool_result","tool_use_id":"b5","content":"ok"}]}}
JSON
cat > "$p3/j3.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c0","name":"Read","input":{"file_path":"x"}},{"type":"tool_use","id":"c1","name":"mcp__graphify__query_graph","input":{}},{"type":"tool_use","id":"c2","name":"mcp__qmd__query","input":{"searches":[]}},{"type":"tool_use","id":"c3","name":"Bash","input":{"command":"bash scripts/lib/qmd-bounded.sh search x"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c0","content":"ok"},{"type":"tool_result","tool_use_id":"c3","is_error":true,"content":"Exit code 1\nfailed"}]}}
JSON

cell() { printf '%s\n' "$1" | awk -F'\t' -v sec="$2" -v colname="$3" '
  /^== / { split($0, a, " "); cur = a[2]; next }
  cur == sec && $1 == "scope" { for (i = 1; i <= NF; i++) if ($i == colname) c = i }
  cur == sec && $1 == "all" && $2 == "claude" && $3 == "main" { print $c }'; }

out1="$(bash scripts/eval/worker-digest/graph-use-report.sh --days 36500 --root "$work/neg/claude/projects" 2>&1)" || fail "neg report exited nonzero: $out1"
[ "$(cell "$out1" graph calls)/$(cell "$out1" graph query)" = "0/0" ] || fail "foo.sh -c or echo sh -c counted as graph call: $(cell "$out1" graph calls)/$(cell "$out1" graph query)"

out2="$(bash scripts/eval/worker-digest/graph-use-report.sh --days 36500 --root "$work/pos/claude/projects" 2>&1)" || fail "pos report exited nonzero: $out2"
[ "$(cell "$out2" graph calls)/$(cell "$out2" graph query)/$(cell "$out2" graph with_graph_ok)" = "5/5/1" ] || fail "zsh/if/env/path-eq cases not counted: $(cell "$out2" graph calls)/$(cell "$out2" graph query)/$(cell "$out2" graph with_graph_ok)"

out3="$(bash scripts/eval/worker-digest/graph-use-report.sh --days 36500 --root "$work/mcp/claude/projects" 2>&1)" || fail "mcp report exited nonzero: $out3"
[ "$(cell "$out3" graph calls)/$(cell "$out3" graph with_graph_ok)" = "1/0" ] || fail "unexpected mcp graph counts: $(cell "$out3" graph calls)/$(cell "$out3" graph with_graph_ok)"
[ "$(cell "$out3" qmd with_search)/$(cell "$out3" qmd with_search_ok)/$(cell "$out3" qmd wrapper_fail)" = "1/0/1" ] || fail "unexpected qmd counts: $(cell "$out3" qmd with_search)/$(cell "$out3" qmd with_search_ok)/$(cell "$out3" qmd wrapper_fail)"
grep -qF "a call with no tool_result, such as a session that ended mid-call, is not answered" <<<"$out3" || fail "missing full no-result sentence"
grep -qF "zsh -c" <<<"$out3" || fail "missing zsh -c in counted line"
grep -qF "bash -e -c" <<<"$out3" || fail "missing bash -e -c in not counted line"
echo "EVIDENCE-CLAIM holds"
