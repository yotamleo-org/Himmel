---
description: List the model lanes this machine can use; not live workers. Use when choosing a dispatch lane.
---

Run `node scripts/lanes/resolve.mjs` from the repo root and present the output verbatim as the set of lanes available for delegation on this machine. Do NOT route work to any lane not listed. The invariant routing policy (delegate down, escalate up, name the model on every dispatch, raise effort before tier) is unchanged and lives in CLAUDE.md.

When the work has an effort-assess record (`himmel-ops:effort-assess`), also run `node scripts/lanes/effort-route.mjs <record.json>` and show its `advisory` line: the recommended `WORKER_SESSION_EFFORT`, whether an independent review is wanted, or plan-first/split when sigma is too wide. It recommends effort only, never a tier; Opus/Fable still need the Tier line. The rules are the routing table `scripts/lanes/routing-table.json` (rows P1 and W1 to W4), read through `scripts/lanes/route.mjs`; the lane list ends with the route of every kind of work (`node scripts/lanes/resolve.mjs --routes` prints just those).
