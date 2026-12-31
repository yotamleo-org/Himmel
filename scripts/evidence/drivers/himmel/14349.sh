#!/usr/bin/env bash
# evidence: the Status ticket page takes where a proof runs from the ticket's own lines, not from a code example, and shows nothing for a target that is not one of the four.
# verify: fix
# mutate: scripts/jira/src/commands/mirror.ts::proofTarget: ${q(hasProof
# tools: bun
# not-shown: a live Jira and a browser. Made-up tickets go through the mirror writer and the page's reader under Bun (https://bun.sh).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14349.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h" "$w/mirror" || { echo "setup: no folders"; exit 2; }

cat >"$w/scene.mjs" <<'EOF'
const root = process.env.SCENE_ROOT, dir = process.env.SCENE_DIR;
const { renderIssue } = await import(`${root}/scripts/jira/src/commands/mirror.ts`);
const { createMirror } = await import(`${root}/scripts/config-ui/status-jira.ts`);
const { proofLine } = await import(`${root}/scripts/config-ui/public/status-ticket.js`);
const block = (type, text) => ({ type, content: [{ type: "text", text }] });
const tickets = {
  "PROJ-1": [block("codeBlock", "proof_target: container\nneeds_model_call: yes"), block("paragraph", "proof_target: microvm"), block("paragraph", "needs_model_call: no")],
  "PROJ-2": [block("paragraph", "proof_target: vm")],
};
for (const [key, content] of Object.entries(tickets))
  await Bun.write(`${dir}/${key}.md`, renderIssue({ key, fields: { summary: "Proof", description: { type: "doc", content } } }, []));
const { issues } = await createMirror(dir, "PROJ").read();
const line = (key) => proofLine({ proof: issues.get(key).proof });
console.log(`ticket with a code example: "${line("PROJ-1")}"`);
console.log(`ticket with a target that does not exist: "${line("PROJ-2")}"`);
process.exit(line("PROJ-1") === "Proof runs in: microvm · no model call" && line("PROJ-2") === "" ? 0 : 1);
EOF

NODE_ENV=test HOME="$w/h" JIRA_SECTOR_FIELD=" " SCENE_ROOT="$tree" SCENE_DIR="$w/mirror" bun "$w/scene.mjs" || fail "the ticket page shows a proof target the ticket does not set"
echo "EVIDENCE-CLAIM holds"
