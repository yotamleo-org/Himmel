#!/usr/bin/env bash
# evidence: the doctor lets an open ticket own a maintainer-inherit (env) refusal, and looks up merged worktree branches in one request
# verify: fix
# mutate: scripts/himmel-doctor.sh::        | .rule |= (if type == "string" then sub(" \\((env|session-db)\\)\\z"; "") else . end)
# not-shown: GitHub itself (a stand-in answers gh api graphql, https://docs.github.com/en/graphql/reference/objects#repository), more than 100 branches and the probe deadline (the suite covers both)
set -uo pipefail

[ -f scripts/himmel-doctor.sh ] || { echo "setup: no doctor"; exit 2; }
t="$(mktemp -d -t ev-12153.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/mirror" "$t/home" "$t/claude" "$t/bin"
printf '%s\n' '{"v":1,"kind":"refusal","guard":"guard-t3-thread-tools","rule":"maintainer-inherit (env)","instance":""}' > "$t/rows.jsonl"
printf -- '---\nkey: "ACME-1"\nstatusCategory: "To Do"\n---\n\nguard-t3-thread-tools rule maintainer-inherit\n' > "$t/mirror/ACME-1.md"
setup() { echo "setup: no scratch repo"; exit 2; }
git init -q "$t/repo" || setup
git -C "$t/repo" -c user.email=fixture -c user.name=fixture -c commit.gpgsign=false commit -q --allow-empty -m init || setup
git -C "$t/repo" worktree add -q -b feat/one "$t/one" || setup
git -C "$t/repo" worktree add -q -b feat/two "$t/two" || setup
cat > "$t/bin/gh" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$t/calls"
echo '{"data":{"repository":{"b0":{"totalCount":0},"b1":{"totalCount":0}}}}'
EOF
chmod +x "$t/bin/gh"

run() { HOME="$t/home" CLAUDE_DIR="$t/claude" bash scripts/himmel-doctor.sh --root "$PWD" --no-color "$@" 2>&1; }
c101="$(HIMMEL_JIRA_MIRROR="$t/mirror" HIMMEL_GUARD_REFUSALS_LOG="$t/rows.jsonl" run --only C101)"
c7="$(DOCTOR_WORKTREE_ROOT="$t/repo" FORGE=github GH_CMD="$t/bin/gh" run --only C7)"
printf '%s\n%s\n' "$c101" "$c7"

if grep 'OK   C101-guard-refusals' <<< "$c101" >/dev/null && grep 'OK   C7-shipped' <<< "$c7" >/dev/null \
    && [ "$(cat "$t/calls" 2>/dev/null)" = "api graphql" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the refusal stays unowned, or the merged lookup was not one request"
exit 1
