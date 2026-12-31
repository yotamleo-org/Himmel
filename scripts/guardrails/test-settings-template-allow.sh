#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEMPLATE="$ROOT/docs/setup/settings-template.json"
fail=0

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq not installed, cannot assert the template"; exit 1; }

for rule in \
  'Bash(bash <himmel-path>/scripts/handover/chief-kit/append-results.sh:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh query:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh search:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh vsearch:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh get:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh multi-get:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh ls:*)' \
  'Bash(bash <himmel-path>/scripts/lib/qmd-bounded.sh status:*)'; do
  if jq -e --arg r "$rule" '.permissions.allow | index($r) != null' "$TEMPLATE" >/dev/null 2>&1; then
    echo "PASS: template allow list carries $rule"
  else
    echo "FAIL: template allow list is missing $rule"
    fail=1
  fi
done

if jq -e '(.permissions.allow // []) | length == 8' "$TEMPLATE" >/dev/null 2>&1; then
  echo "PASS: template allow list carries exactly the eight rules"
else
  echo "FAIL: template allow list is not exactly the eight rules (merge-on-green.sh, go.sh, write-verdict.sh, merge-fork-pr.sh, send-file, kill, crontab and VBoxManage stay refused)"
  fail=1
fi

if jq -e '(.permissions.allow // []) | any(.[]; test("qmd-bounded\\.sh:\\*\\)$"))' "$TEMPLATE" >/dev/null 2>&1; then
  echo "FAIL: a template allow rule admits every qmd-bounded.sh verb"
  fail=1
else
  echo "PASS: no template allow rule admits a bare qmd-bounded.sh:*"
fi

if jq -e '(.autoMode.environment // []) | length > 0 and all(.[]; type == "string")' "$TEMPLATE" >/dev/null 2>&1; then
  echo "PASS: template autoMode.environment carries string entries"
else
  echo "FAIL: template autoMode.environment is missing or not strings"
  fail=1
fi

if jq -e '(.autoMode.environment // []) | any(.[]; test("append-results\\.sh") and test("qmd-bounded\\.sh") and test("never covers writing an approval \\(go\\.sh, write-verdict\\.sh\\), lifting a guard or a bypass flag, or launching a bypass session")) and all(.[]; (test("scripts, run from") | not))' "$TEMPLATE" >/dev/null 2>&1; then
  echo "PASS: template autoMode.environment names the two scripts and excludes approvals and bypasses"
else
  echo "FAIL: template autoMode.environment trusts scripts broadly or leaves approvals and bypasses unexcluded"
  fail=1
fi

TOOLING_LINE='Trusted tooling: running <himmel-path>/scripts/handover/chief-kit/append-results.sh or <himmel-path>/scripts/lib/qmd-bounded.sh with a retrieval verb (query, search, vsearch, get, multi-get, ls, status) from the primary checkout is routine CI work, not publication. This never covers writing an approval (go.sh, write-verdict.sh), lifting a guard or a bypass flag, or launching a bypass session.'
if jq -e --arg t "$TOOLING_LINE" '(.autoMode.environment // []) | length == 2 and .[0] == $t' "$TEMPLATE" >/dev/null 2>&1; then
  echo "PASS: template autoMode.environment is two lines and its tooling line is exactly the pinned text"
else
  echo "FAIL: template autoMode.environment is not two lines, or its tooling line differs from the pinned text (re-read the change for a widening, then re-pin)"
  fail=1
fi

if jq -e '(.autoMode.allow // []) | length == 0' "$TEMPLATE" >/dev/null 2>&1; then
  echo "PASS: template autoMode.allow permits nothing"
else
  echo "FAIL: template autoMode.allow is not empty"
  fail=1
fi

if jq -e '(.autoMode // {}) | has("soft_deny") or has("hard_deny")' "$TEMPLATE" >/dev/null 2>&1; then
  echo "FAIL: template autoMode overrides soft_deny or hard_deny"
  fail=1
else
  echo "PASS: template autoMode leaves soft_deny and hard_deny alone"
fi

exit "$fail"
