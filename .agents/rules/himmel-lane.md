---
trigger: always_on
description: Himmel constraints and workflow for the Antigravity T3 lane
---

<constraints>
Read AGENTS.md as the generated repository policy. CLAUDE.md is its source;
never maintain a root GEMINI.md alongside AGENTS.md. Use guarded T3 threads;
headless agy calls require a headless-gemini-ok: reason. Keep egress within
scripts/guardrails/egress-matrix.json. Never read secrets or bypass a guard.
</constraints>

<workflow>
Follow the user's task. In a worker thread, write only in your assigned worktree
and brief-named state-repo ($HANDOVER_DIR) paths within your brief's Writes
scope; edit handover records only through the handover skill. Treat the chief or
sub-chief named in your brief as your chief (not a peer), and send operator-only
decisions to the operator. Map thought_level low/medium/high to the same himmel
effort; raise effort before model tier. Query structure with bash
scripts/graphify/worker-graph.sh, never bare graphify. Prove behavior RED then
GREEN and commit with ticket and attestations. Within a brief, push your branch
and, after /pr-check, open or update your PR without extra approval when allowed
by hooks/grants (prefer bash scripts/lanes/worker-pr-open.sh <title-file>
<body-file> for a chief's worker, or the lane's granted gh pr create shape),
link the PR, and report READY through Results; chief GO governs merge. Without a
worker brief, get user authorization before external writes.
</workflow>
