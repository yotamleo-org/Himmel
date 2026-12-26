#!/usr/bin/env bash
# evidence: A required-parent remainder conflict and the required parent of a child both drop once a later applied operator removal took the child out of the version, while a child with no later removal keeps its conflict and a removal filed before a newer re-intake leaves that intake in force, proven under bun test (https://bun.sh/docs/cli/test).
# verify: fix
# not-shown: a live release run against a real Jira project (https://bun.sh/docs/cli/test)
# mutate: scripts/jira/src/release/release-state.ts::if (parentKey === null || removedSince(q, l.requests.verified, l.rulings.verified)) continue;
# tools: bun
# billed-exempt: runs the local release-state suite; no model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/jira/src/release/release-state.test.ts ] || fail "no release-state suite at this ref"

pre="${TMPDIR:?}/fence-allow.ts" # prim-ok: the driver runs alone in the sandbox, without the shared lib
cat > "$pre" <<'EOF'
import { mock, vi } from 'bun:test';
import { resolve } from 'node:path';
if (!('hoisted' in vi)) Object.assign(vi, { hoisted: <T>(f: () => T) => f(), mock: () => undefined, unstubAllEnvs: () => undefined });
const target = resolve('scripts/jira/src/release/fence-ancestry.ts');
const real = await import(target);
mock.module(target, () => ({ ...real, walk: () => ({ stop: 'allow' }) }));
EOF

n=0
for t in 'a later applied operator removal drops' 'with no later removal the conflict still fires' 'a removal before a newer re-intake'; do
    n=$((n + 1))
    echo "$n. bun test --preload fence-allow scripts/jira/src/release/release-state.test.ts -t '$t'"
    out="$(bun test --preload "$pre" scripts/jira/src/release/release-state.test.ts -t "$t" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E '^ *[0-9]+ (pass|fail)$'
    echo "   exit $rc"
    [ "$rc" -eq 0 ] || fail "the release-state suite failed: $t"
    printf '%s\n' "$out" | grep -qE '^ *1 pass$' || fail "not shown passing: $t"
done
echo "EVIDENCE-CLAIM holds"
exit 0
