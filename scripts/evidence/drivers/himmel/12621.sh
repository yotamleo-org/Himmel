#!/usr/bin/env bash
# evidence: the launch settings of every profile deny each tool the profile names, so the lane-review settings deny Write, Edit and NotebookEdit, and an implementation profile keeps its write tools
# verify: fix
# mutate: scripts/lanes/plugin-profiles.mjs::if (Array.isArray(spec?.disallowedTools))
# not-shown: the combined profile and the T3 instance, which the profile suite covers (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-deny.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/deny.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
const src = process.argv[2];
const PP = await import(`${src}/scripts/lanes/plugin-profiles.mjs`);
const reg = JSON.parse(readFileSync(`${src}/scripts/lanes/plugin-profiles.json`, 'utf8'));
const deny = (name) => PP.resolveProfile(reg, name, { installed: [] }).permissions?.deny ?? [];
const gaps = Object.keys(reg.profiles).flatMap((name) => [...(reg.profiles[name]?.denyTools ?? []), ...(reg.profiles[name]?.disallowedTools ?? [])]
  .filter((tool) => !deny(name).includes(tool)).map((tool) => `${name}:${tool}`));
if (gaps.length) { console.log(`not denied: ${gaps.join(' ')}`); process.exit(1); }
if (['Write', 'Edit'].some((tool) => deny('worker-impl').includes(tool))) { console.log('worker-impl lost its write tools'); process.exit(1); }
EOF

node "$w/deny.mjs" "$src" || fail "a profile does not deny a tool it names"
echo "ok   every profile denies each tool it names"
echo "ok   an implementation profile keeps its write tools"
echo "EVIDENCE-CLAIM holds"
