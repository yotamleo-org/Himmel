#!/usr/bin/env bash
# evidence: one command shows what each open PR and judged branch waits for, says MERGE only for a head that go.sh has signed and whose checks pass again, and a plain run changes no file (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/chief-kit/line-board.sh::elif [ "$go" = "?" ]
# not-shown: the live GitHub read and a real ready-check run, since the sandbox has no network (https://cli.github.com/manual/gh_pr_list)
set -u
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
for tool in git jq node openssl; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done
suite=scripts/handover/chief-kit/test-line-board.sh
[ -f "$suite" ] || fail "no command shows what the open PRs wait for"
out="$(bash "$suite" --claim 2>&1)"
rc=$?
grep -E '^(ok|FAIL) - (#101|#104|#105|#108|#111|#115|#122|#126|#127|#130|#131|exit code|GO at|no run|old database|the missing read)' <<< "$out"
tail -n 1 <<< "$out"
[ "$rc" -eq 0 ] || fail "a row of the board says something else than its sources"
grep -qxF 'test-line-board: all passed' <<< "$out" || { echo "setup: the suite did not run"; exit 2; }
echo "EVIDENCE-CLAIM holds"
