#!/usr/bin/env bash
# evidence: A Bug draft that only speculates in Proof is refused and names both Repro forms, a draft that states it was reproduced or is unverified passes, and a Task draft needs no such line; and qa-reproduce.mjs runs a reported failure on an unpatched commit: PREEXISTING exit 0 when the symptom shows, NOT-REPRODUCED exit 1 when it never does, INCONCLUSIVE exit 2 when the command cannot start.
# verify: feature
# mutate: scripts/qa/qa-reproduce.mjs::if (exit === 126 || exit === 127) return stop(
# not-shown: the create command's needs-repro label and the edit exemption, which the vitest suite covers without a live Jira (https://github.com/yotamleo-org/Himmel)
# not-shown: qa-reproduce.mjs with a flaky, killed or timed-out command or a full suite queue, and macOS, which has no bwrap (https://github.com/containers/bubblewrap)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cli=marketplace/plugins/himmel-ops/scripts/ticket-policy-cli.mjs
[ -f "$cli" ] || fail "no ticket policy CLI at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13218.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

check() {
  printf '## Impact\na\n\n## What\nb\n\n## Why\nc\n\n## Plan\n1. d\n\n## DoD\n- e\n\n## Proof\n%s\n\n## Agent detail\nf\n' "$2" > "$w/draft.md"
  node "$cli" --type "$1" --draft "$w/draft.md"
}

echo "1. a speculative Bug is refused"
out="$(check Bug 'It looks broken in the logs.')" || fail "the policy did not run"
echo "$out"
case "$out" in *"Repro: reproduced"*"Repro: unverified"*) ;; *) fail "a speculative Bug passed" ;; esac

echo "2. a stated verdict passes, and a Task needs none"
out="$(check Bug 'Repro: reproduced - run a.sh, it exits 1')" || fail "the policy did not run"
[ -z "$out" ] || fail "a reproduced Bug was refused: $out"
out="$(check Bug 'Repro: unverified - no rig')" || fail "the policy did not run"
[ -z "$out" ] || fail "an unverified Bug was refused: $out"
out="$(check Task 'It looks broken in the logs.')" || fail "the policy did not run"
[ -z "$out" ] || fail "a Task was asked for a Repro line: $out"

echo "3. a reported failure is run on the unpatched commit before any fix"
tool="$PWD/scripts/qa/qa-reproduce.mjs"
[ -f "$tool" ] || fail "no qa-reproduce.mjs at this ref"
git init -q "$w/fixture" || fail "no fixture repository"
printf 'echo "total is 3, not 4"\nexit 1\n' > "$w/fixture/total.sh"
git -C "$w/fixture" add total.sh || fail "the fixture was not staged"
git -C "$w/fixture" -c user.name=t -c user.email=t -c commit.gpgsign=false commit -q -m fixture || fail "the fixture was not committed"

reproduce() {
  local name="$1" symptom="$2" want="$3" verdict="$4" rc got
  shift 4
  (cd "$w/fixture" && HIMMEL_SUITE_SEMAPHORE_DIR="$w/slots" node "$tool" --ticket ABC-12 --rev HEAD --expected 'total is 4' --symptom "$symptom" --class seam --out "$w/$name" -- "$@") > "$w/$name.txt" 2>&1
  rc=$?
  got="$(node -p 'const b = JSON.parse(require("fs").readFileSync(process.argv[1])); [b.verdict, b.infra].filter(Boolean).join(" ")' "$w/$name/bundle.json" 2>/dev/null)" || got="no bundle"
  echo "   $name: $got, exit $rc"
  [ "$rc" -eq "$want" ] && [ "$got" = "$verdict" ] || fail "$name should be $verdict with exit $want"
}

reproduce real-failure 'total is 3' 0 PREEXISTING bash total.sh
reproduce never-shown 'total is 5' 1 NOT-REPRODUCED bash total.sh
reproduce cannot-start 'total is 3' 2 'INCONCLUSIVE replay-error' no-such-program-qa
echo "EVIDENCE-CLAIM holds"
