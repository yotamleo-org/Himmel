#!/usr/bin/env bash
# evidence: the merge check and the upload check take a change of code whose text shows a proof once under one heading, and refuse it when that part is empty
# verify: feature
# mutate: scripts/handover/chief-kit/ready-check.sh::[ "$ev_need" != "evidence: required" ] || printf
# not-shown: a real pull request on GitHub; the answers of gh are made up (https://github.com/cli/cli is not run)
# not-shown: the texts for workers and judges, which no program runs
set -u

kit="scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

ROOT="$PWD" bash -c '
. "$(dirname "$0")/tests/testlib-ready-check.sh"
filled="## Proof\nBefore: the page stayed empty. After: it lists both changes.\n"
empty="## Proof\n<!-- before and after -->\n"
mkdir -p "$tmp/evbin" "$tmp/plain"
printf "## Proof\n\nRun the page and read it.\n" > "$tmp/plain/$KP-100.md"
printf "%s\n" "#!/usr/bin/env bash" "case \"\$*\" in" "    \"api repos/\"*\"/issues/\"*\"/comments\"*) echo \"[]\"; exit 0 ;;" "esac" "exec \"$tmp/bin/gh\" \"\$@\"" > "$tmp/evbin/gh"
chmod +x "$tmp/evbin/gh"
row() { reset_stubs; PATH="$tmp/evbin:$PATH" STUB_RED="\n$1" RUN_JIRA_MIRROR="$tmp/plain" run 2>&1 | grep -m1 -F "] 25. "; }

up="$tmp/upload"
git init -q -b main "$up" && cd "$up" || exit 1
git -c user.name=t -c user.email=t commit -q --allow-empty -m base
git update-ref refs/remotes/origin/main HEAD
git checkout -q -b topic && touch code.sh && git add code.sh
git -c user.name=t -c user.email=t commit -q -m code
echo "feat(ci): [TEST-1] one proof" > title
upload() (
    export JIRA_PROJECT_KEY="TEST"
    printf "## User summary\nPeople see on one page what this change does for them.\n\n$1" > body
    said=$(TRACKER=jira bash "$ROOT/scripts/ci/check-pr-body-local.sh" title body 2>&1) && echo "let through" || printf "refused: %s\n" "$said" | head -n 1
)
u_filled=$(upload "$filled"); u_empty=$(upload "$empty")
cd "$ROOT" || exit 1
m_filled=$(row "$filled"); m_empty=$(row "$empty")
echo "The text shows a proof under its heading"
echo "  upload check: ${u_filled:0:130}"
echo "  merge check:  ${m_filled:0:130}"
echo "The heading is there and nothing under it"
echo "  upload check: ${u_empty:0:130}"
echo "  merge check:  ${m_empty:0:130}"
[[ $u_filled == "let through" && $m_filled == "[PASS] 25. "* && $u_empty == refused:* && $m_empty == "[FAIL] 25. "* ]] || { echo "EVIDENCE-CLAIM fails: the lines above"; exit 1; }
echo "EVIDENCE-CLAIM holds"
' "$PWD/$kit/evidence-14587"
