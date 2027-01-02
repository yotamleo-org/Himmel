#!/usr/bin/env bash
# feature: install
# evidence: the doctor lets an open ticket own a maintainer-inherit (env) refusal, looks up merged worktree branches in one request, and warns with how far it got when an unlanded-work scan runs out of its time budget
# verify: fix
# mutate: scripts/doctor/branches.mjs::if (/^\d+$/.test(text)) seconds = Number(text);
# not-shown: GitHub itself (a stand-in answers gh api graphql, https://docs.github.com/en/graphql/reference/objects#repository), more than 100 branches, the probe deadline, a real slow repository (the budget is set to 0 here, see https://git-scm.com/docs/git-for-each-ref), the --health scan and the budget the doctor sets in a full run (the suites cover them)
set -uo pipefail

[ -f scripts/himmel-doctor.sh ] || { echo "setup: no doctor"; exit 2; }
[ -f scripts/unlanded-work.sh ] || { echo "setup: no script"; exit 2; }
t="$(mktemp -d -t ev-12153.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/mirror" "$t/home" "$t/claude" "$t/bin"
printf '%s\n' '{"v":1,"kind":"refusal","guard":"guard-t3-thread-tools","rule":"maintainer-inherit (env)","instance":""}' > "$t/rows.jsonl"
printf -- '---\nkey: "ACME-1"\nstatusCategory: "To Do"\n---\n\nguard-t3-thread-tools rule maintainer-inherit\n' > "$t/mirror/ACME-1.md"
setup() { echo "setup: no scratch repo"; exit 2; }
g() { git -C "$1" -c user.email=fixture -c user.name=fixture -c commit.gpgsign=false "${@:2}"; }
git init -q "$t/repo" || setup
g "$t/repo" commit -q --allow-empty -m init || setup
git -C "$t/repo" worktree add -q -b feat/one "$t/one" || setup
git -C "$t/repo" worktree add -q -b feat/two "$t/two" || setup
cat > "$t/bin/gh" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$t/calls"
echo '{"data":{"repository":{"b0":{"totalCount":0},"b1":{"totalCount":0}}}}'
EOF
chmod +x "$t/bin/gh"
git init -q "$t/slow" || setup
g "$t/slow" commit -q --allow-empty -m init || setup
g "$t/slow" update-ref refs/remotes/origin/main HEAD || setup
g "$t/slow" checkout -q -b feat/one || setup
g "$t/slow" commit -q --allow-empty -m work || setup

run() { HOME="$t/home" CLAUDE_DIR="$t/claude" bash scripts/himmel-doctor.sh --root "$PWD" --no-color "$@" 2>&1; }
c101="$(HIMMEL_JIRA_MIRROR="$t/mirror" HIMMEL_GUARD_REFUSALS_LOG="$t/rows.jsonl" run --only C101)"
c7="$(DOCTOR_WORKTREE_ROOT="$t/repo" FORGE=github GH_CMD="$t/bin/gh" run --only C7)"
c23="$(UNLANDED_BUDGET_SECS=0 DOCTOR_UNLANDED_DIR="$t/slow" GH_CMD="$t/no-gh" run --only C23)"
printf '%s\n%s\n%s\n' "$c101" "$c7" "$c23"

if grep 'OK   C101-guard-refusals' <<< "$c101" >/dev/null && grep 'OK   C7-shipped' <<< "$c7" >/dev/null \
    && [ "$(cat "$t/calls" 2>/dev/null)" = "api graphql" ] \
    && grep 'WARN C23-unlanded: .*not judged healthy: looked at 0 of 1 ' <<< "$c23" >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the refusal stays unowned, the merged lookup was not one request, or a scan past its budget did not say how far it got"
exit 1
