#!/usr/bin/env bash
# Tests for check-live-caller.sh: which references make an added script wired.
# Usage: bash scripts/testing/test-check-live-caller.sh
# Promise: this suite fails when a prose, comment, test-only or dead-island mention counts as a live caller, a registered evidence driver or proof check is refused (or an unregistered path accepted), or a pending file outside the temp dir and repo is read
# shellcheck disable=SC2015,SC2016  # ok/no never fail; the printf bodies are literal fixture text
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -n "${TMPDIR:-}" ]; then T="$(mktemp -d "$TMPDIR/check-live-caller.XXXXXX")" || exit 1
else T="$(mktemp -d -t check-live-caller.XXXXXX)" || exit 1; fi
[ -d "$T" ] || exit 1
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }

R="$T/repo"
mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/ci" "$R/scripts/handover" "$R/scripts/tools" "$R/scripts/lib" \
  "$R/scripts/observability" "$R/scripts/himmelctl/lib" "$R/docs" "$R/marketplace/plugins/p/skills/s" "$R/.github/workflows" "$R/scripts/evidence" "$R/scripts/proof"
cp "$HERE/check-live-caller.sh" "$R/scripts/testing/"
cp "$HERE/../lint/ticket-ref-allow.tsv" "$R/scripts/lint/"
printf 'bash scripts/handover/wired.sh\nnode scripts/handover/wired.mjs\nbash scripts/handover/wired-chain.sh\n' > "$R/scripts/ci/run-shell-tests.sh"
printf '#!/usr/bin/env bash\n# bash scripts/tools/cmt.sh\ndir=scripts/tools\nbash "$dir/real.sh"\n. scripts/lib/libreal.sh\necho hi # bash scripts/tools/trail.sh\nbash scripts/tools/big.sh\n' > "$R/scripts/handover/wired.sh"
awk 'BEGIN { for (i = 0; i < 20000; i++) print "echo padding padding padding" }' >> "$R/scripts/handover/wired.sh"
printf '// scripts/tools/jscmt.mjs\n/* scripts/tools/jsblock.mjs\n   more */\nimport "./x.mjs"\nconst a = "scripts/tools/jsreal.mjs"\n' > "$R/scripts/handover/wired.mjs"
printf '#!/usr/bin/env bash\nbash scripts/tools/chain.sh\n' > "$R/scripts/handover/wired-chain.sh"
printf 'scripts/tools/mdonly.sh\n' > "$R/docs/runbook.md"
printf 'x\tscripts/tools/mdonly.sh\n' > "$R/scripts/lib/reg.tsv"
printf '{"a":"scripts/tools/mdonly.sh","b":"scripts/tools/ledgeronly.py"}\n' > "$R/scripts/observability/ledgers.json"
printf '#!/usr/bin/env bash\nbash scripts/tools/testonly.sh\n' > "$R/scripts/handover/test-wired.sh"
printf '#!/usr/bin/env bash\nbash scripts/tools/islandB.sh\n' > "$R/scripts/tools/islandA.sh"
printf '```bash\nbash scripts/tools/skillfence.sh\necho ok # bash scripts/tools/skilltrail.sh\n```\n\nThe `scripts/tools/skillprose.sh` helper is described here and scripts/tools/skillbare.sh too.\nRun `bash scripts/tools/skillinline.sh` first, or `scripts/tools/skillargs.sh --dry-run`.\n' > "$R/marketplace/plugins/p/skills/s/SKILL.md"
mkdir -p "$R/.agents/skills/s" "$R/marketplace/plugins/p/skills/s/fixtures/x" "$R/.github/scripts"
printf '```bash\nbash scripts/tools/agentsfence.sh\n```\n' > "$R/.agents/skills/s/SKILL.md"
printf '```bash\nbash scripts/tools/fixskill.sh\n```\n' > "$R/marketplace/plugins/p/skills/s/fixtures/x/SKILL.md"
printf '#!/usr/bin/env bash\nbash scripts/tools/ghhelper.sh\n' > "$R/.github/scripts/helper.sh"
printf 'name: ci\non: push\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: bash scripts/tools/wfrun.sh\n      # - run: bash scripts/tools/wfcomment.sh\n' > "$R/.github/workflows/ci.yml"
printf '{"scripts":{"build":"bash scripts/tools/pkgbuild.sh","test":"bash scripts/tools/pkgtest.sh"}}\n' > "$R/package.json"
printf '{"jobs":[{"script": "scripts/tools/cad.sh"}]}\n' > "$R/scripts/himmelctl/lib/cadence-registry.json"
printf 'name: e\non: push\nenv:\n  run: bash scripts/tools/envrun.sh\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: bash scripts/tools/envreal.sh\n' > "$R/.github/workflows/env.yml"
printf 'name: q\non: push\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: |\n          echo " # start"; bash scripts/tools/qhash.sh\n          echo hi # bash scripts/tools/wftrail.sh\n' > "$R/.github/workflows/q.yml"
printf 'x = 1# scripts/tools/pyhash.sh\nsubprocess.run(["bash", "scripts/tools/pyreal.sh"])\n' > "$R/scripts/handover/wired.py"
printf 'echo a;# bash scripts/tools/semihash.sh\n' >> "$R/scripts/handover/wired.sh"
printf 'name: y\non: push\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: "echo ready # bash scripts/tools/yamlcmt.sh"\n      - run: "bash scripts/tools/yamlreal.sh"\n' > "$R/.github/workflows/y.yml"
printf 'name: e2\non: push\nenv: # configuration\n  run: bash scripts/tools/envcmt.sh\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: echo hi\n' > "$R/.github/workflows/env2.yml"
printf 'echo state[ready]#1 && bash scripts/tools/brkhash.sh\n' >> "$R/scripts/handover/wired.sh"
mkdir -p "$R/marketplace/plugins/p/skills/t"
printf '~~~bash\nbash scripts/tools/tildefence.sh\n~~~\n\n````sh\nbash scripts/tools/quadfence.sh\n```\nbash scripts/tools/innerclose.sh\n````\n\n```\nbash scripts/tools/untagged.sh\n```\n' > "$R/marketplace/plugins/p/skills/t/SKILL.md"
git init -q -b main "$R" || exit 1
git -C "$R" config user.email t@t || exit 1
git -C "$R" config user.name t || exit 1
git -C "$R" add -A && git -C "$R" commit -q -m "chore: base" || exit 1
for n in skilltrail agentsfence fixskill ghhelper big cmt real libreal trail mdonly testonly skillfence skillprose skillbare skillinline skillargs envrun envreal qhash wftrail pyhash pyreal semihash yamlcmt yamlreal envcmt brkhash tildefence quadfence innerclose untagged wfrun wfcomment pkgbuild pkgtest cad chain islandB lonely; do
  printf '#!/usr/bin/env bash\n:\n' > "$R/scripts/tools/$n.sh"
done
for n in jscmt jsblock jsreal; do printf 'export {}\n' > "$R/scripts/tools/$n.mjs"; done
printf 'x\n' > "$R/scripts/tools/ledgeronly.py"
git -C "$R" add -A && git -C "$R" commit -q -m "feat: add tools" || exit 1

live() {
  local want="$1" label="$2" rc=0 out
  shift 2
  out=$(cd "$R" && bash scripts/testing/check-live-caller.sh HEAD "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] && ok "$label" || no "$label (rc=$rc want $want): $out"
}

echo "== L callers that count =="
live 0 "L1 a real invocation line in a wired script" scripts/tools/real.sh
live 0 "L2 a sourced library in a wired script" scripts/tools/libreal.sh
live 0 "L3 a workflow run step" scripts/tools/wfrun.sh
live 0 "L4 a non-test package.json script" scripts/tools/pkgbuild.sh
live 0 "L5 a cadence-registry script field" scripts/tools/cad.sh
live 0 "L6 a JS string path in a wired .mjs" scripts/tools/jsreal.mjs
live 0 "L7 a script a wired script calls through a chain" scripts/tools/chain.sh
live 0 "L8 a SKILL.md fenced shell block" scripts/tools/skillfence.sh
live 1 "U17 a SKILL.md inline backticked runner command is not a caller (fenced blocks only)" scripts/tools/skillinline.sh
live 1 "U18 a SKILL.md inline path with arguments is not a caller" scripts/tools/skillargs.sh
live 1 "U19 a top-level env: key named run is not a step" scripts/tools/envrun.sh
live 0 "L14 a real step after a top-level env: block" scripts/tools/envreal.sh
live 0 "L15 a quoted # inside a workflow run command keeps the invocation after it" scripts/tools/qhash.sh
live 1 "U20 a real trailing # comment in a workflow run command does not count" scripts/tools/wftrail.sh
live 1 "U21 a python x = 1# comment (no space) does not count" scripts/tools/pyhash.sh
live 0 "L16 a quoted path in a python call counts" scripts/tools/pyreal.sh
live 1 "U22 a shell comment after a separator (echo a;# name) does not count" scripts/tools/semihash.sh
live 1 "U24 a # comment inside a YAML-quoted run command does not count" scripts/tools/yamlcmt.sh
live 0 "L20 a YAML-quoted run command that invokes the script counts" scripts/tools/yamlreal.sh
live 1 "U25 an env: block with a trailing comment still hides its keys" scripts/tools/envcmt.sh
live 0 "L21 an unquoted word#1 does not start a shell comment" scripts/tools/brkhash.sh
live 0 "L17 a SKILL.md tilde-fenced shell block" scripts/tools/tildefence.sh
live 0 "L18 a SKILL.md four-backtick shell block" scripts/tools/quadfence.sh
live 0 "L19 a three-backtick line inside a four-backtick fence does not close it" scripts/tools/innerclose.sh
live 1 "U23 an untagged SKILL.md fence does not count" scripts/tools/untagged.sh
live 0 "L11 a name early in a file larger than a pipe buffer (pipefail, early grep exit)" scripts/tools/big.sh
live 0 "L12 a .agents/skills SKILL.md fenced block" scripts/tools/agentsfence.sh
live 0 "L13 a .github/scripts helper that invokes it" scripts/tools/ghhelper.sh
live 0 "L10 several wired scripts at once" scripts/tools/real.sh scripts/tools/cad.sh

echo "== U callers that never count =="
live 1 "U1 only an existing .md, .tsv and ledgers.json name it" scripts/tools/mdonly.sh
live 1 "U2 only ledgers.json names it" scripts/tools/ledgeronly.py
live 1 "U3 only a # comment line in a wired script names it" scripts/tools/cmt.sh
live 1 "U4 only a trailing # comment names it" scripts/tools/trail.sh
live 1 "U5 only a // comment in a wired .mjs names it" scripts/tools/jscmt.mjs
live 1 "U6 only a /* */ block comment in a wired .mjs names it" scripts/tools/jsblock.mjs
live 1 "U7 GUARD: only a test-*.sh names it" scripts/tools/testonly.sh
live 1 "U8 a SKILL.md prose mention (backticked path, no runner) does not count" scripts/tools/skillprose.sh
live 1 "U9 a SKILL.md bare prose mention does not count" scripts/tools/skillbare.sh
live 1 "U15 a trailing # comment inside a SKILL.md fenced block does not count" scripts/tools/skilltrail.sh
live 1 "U16 a SKILL.md under a fixtures/ path does not count" scripts/tools/fixskill.sh
live 1 "U10 a commented-out workflow step does not count" scripts/tools/wfcomment.sh
live 1 "U11 a package.json test script does not count" scripts/tools/pkgtest.sh
live 1 "U12 a script nothing names" scripts/tools/lonely.sh
live 0 "U13a an existing code file in the tree is a caller (reachability is judged over the PR's added set)" scripts/tools/islandB.sh
live 1 "U14 one unwired among wired fails the call" scripts/tools/real.sh scripts/tools/lonely.sh

echo "== R registry-driven proof checks and evidence drivers"
drv=scripts/evidence/drivers; chk=scripts/proof/checks
mkdir -p "$R/$drv/himmel/sub" "$R/$chk/himmel/sub" "$R/$drv/9bad" "$R/$chk/9bad"
bad=()
for d in "$drv" "$chk"; do
  for f in himmel/9001.sh himmel/foo.sh himmel/9002a.sh himmel/sub/9003.sh 9bad/9004.sh; do
    printf '#!/usr/bin/env bash\n:\n' > "$R/$d/$f"
    [ "$f" = himmel/9001.sh ] || bad+=("$d/$f")
  done
done
commit_r() { git -C "$R" add -A && git -C "$R" commit -q -m "$1" || exit 1; }
printf 'DRIVERS=scripts/evidence/drivers\n' > "$R/scripts/evidence/record.sh"
printf 'CHECKS=scripts/proof/checks\n' > "$R/scripts/proof/run.sh"
commit_r "feat: registries and drivers"
live 0 "R1 a registered evidence driver is wired" "$drv/himmel/9001.sh"
live 0 "R2 a registered proof check is wired" "$chk/himmel/9001.sh"
n=0
for f in "${bad[@]}"; do n=$((n+1)); live 1 "R3.$n a non-matching path is not registered: $f" "$f"; done
printf ':\n' > "$R/scripts/evidence/record.sh"; printf ':\n' > "$R/scripts/proof/run.sh"
live 0 "R4 the registry line is read at <ref>, not the working tree (driver)" "$drv/himmel/9001.sh"
live 0 "R5 the registry line is read at <ref>, not the working tree (check)" "$chk/himmel/9001.sh"
commit_r "chore: drop registry lines"
live 1 "R6 without DRIVERS= the driver is unwired" "$drv/himmel/9001.sh"
live 1 "R7 without CHECKS= the check is unwired" "$chk/himmel/9001.sh"
printf 'DRIVERS=scripts/evidence/drivers\n' > "$R/scripts/evidence/record.sh"; printf 'CHECKS=scripts/proof/checks\n' > "$R/scripts/proof/run.sh"
live 1 "R8 a registry line only in the working tree does not count" "$drv/himmel/9001.sh" "$chk/himmel/9001.sh"

echo "== E usage and errors =="
live 2 "E1 no script argument is a usage error"
rc=0; out=$(cd "$R" && bash scripts/testing/check-live-caller.sh nosuchref scripts/tools/real.sh 2>&1) || rc=$?
[ "$rc" -eq 2 ] && ok "E2 an unreadable ref is exit 2" || no "E2 (rc=$rc): $out"
rc=0; out=$(cd "$R" && bash scripts/testing/check-live-caller.sh HEAD scripts/tools/lonely.sh scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q '^UNWIRED scripts/tools/lonely.sh' <<<"$out" && ! grep -q 'real.sh' <<<"$out"; } \
  && ok "E3 only the unwired script gets a line" || no "E3 (rc=$rc): $out"
rc=0; out=$(cd "$R" && bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -qx 'LIVE-CALLER OK' <<<"$out"; } && ok "E4 all wired prints LIVE-CALLER OK" || no "E4 (rc=$rc): $out"
printf 'scripts/handover/wired.sh\n' > "$T/pending"
rc=0; out=$(cd "$R" && LIVE_CALLER_PENDING="$T/pending" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
[ "$rc" -eq 1 ] && ok "E5 a pending caller never counts" || no "E5 (rc=$rc): $out"
ln -s /etc/passwd "$T/escape"
rc=0; out=$(cd "$R" && LIVE_CALLER_PENDING="$T/escape" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'must be a plain file under' <<<"$out"; } && ok "E6 a pending symlink that points outside the temp dir and repo is refused" || no "E6 (rc=$rc): $out"
mkdir "$T/sub"; printf 'scripts/handover/wired.sh\n' > "$T/plainout"
rc=0; out=$(cd "$R" && TMPDIR="$T/sub" LIVE_CALLER_PENDING="$T/plainout" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'must be a plain file under' <<<"$out"; } && ok "E7 a plain pending file outside the temp dir and the repo is refused" || no "E7 (rc=$rc): $out"
mkdir "$T/pdir"
rc=0; out=$(cd "$R" && LIVE_CALLER_PENDING="$T/pdir" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'must be a plain file under' <<<"$out"; } && ok "E8 a pending path that is a directory is refused" || no "E8 (rc=$rc): $out"
printf 'scripts/tools/islandA.sh\n' > "$T/pending"
rc=0; out=$(cd "$R" && LIVE_CALLER_PENDING="$T/pending" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/islandB.sh 2>&1) || rc=$?
[ "$rc" -eq 1 ] && ok "U13b the dead island A -> B: B's only caller is A, still pending" || no "U13b (rc=$rc): $out"

mkdir -p "$T/gitspy"
REAL_GIT="$(command -v git)"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/git.log"\nexec "%s" "$@"\n' "$T" "$REAL_GIT" > "$T/gitspy/git"
chmod +x "$T/gitspy/git"
rm -f "$T/git.log"
rc=0; out=$(cd "$R" && PATH="$T/gitspy:$PATH" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/real.sh 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -q '^grep -lIF ' "$T/git.log"; } \
  && ok "P1 plain-word fixed-string pre-filter (-lIF) runs for live caller search" \
  || no "P1 (rc=$rc): log=$(cat "$T/git.log" 2>/dev/null)"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
