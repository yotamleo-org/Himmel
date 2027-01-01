#!/usr/bin/env bash
# evidence: A line of the order of work whose state sentence starts with MERGING, BEING BUILT, WAITING or NOBODY is taken in with that word as its state, the sentence without it as its next step, and no owner for NOBODY; a line without a word is taken in as before.
# verify: fix
# mutate: scripts/state/order-tables.mjs::return { stage: m?.[1].toLowerCase(), state:
# not-shown: the Status page itself, which the registered browser journey status-now-opens-with-the-work-rows covers
# not-shown: writing the rows into the state database, which scripts/state/tests/import-work.test.mjs covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/state/import-work.mjs ] || fail "no importer at this ref"

node --input-type=module 2>/dev/null <<'JS' || fail "a line of the order is not taken in with its word"
import assert from "node:assert/strict";
import { orderRows } from "./scripts/state/import-work.mjs";
const said = ["MERGING: up", "BEING BUILT: red", "WAITING: held", "NOBODY: unsent", "plain"];
const lines = said.map((s, i) => `| Line ${i + 1} | ${s} | now | lead |`);
const rows = orderRows(`### In front\n| What | State: next step | Runs or waits | Owner |\n|---|---|---|---|\n${lines.join("\n")}\n`);
const got = rows.map((r) => [r.data.stage ?? "-", r.state, r.data.who || "-", r.data.next]);
got.forEach((g, i) => console.log(`line ${i + 1} "${said[i]}" -> word ${g[0]}, state ${g[1]}, owner ${g[2]}, next "${g[3]}"`));
assert.deepEqual(got, [["merging", "running", "lead", "up"], ["being built", "running", "lead", "red"],
    ["waiting", "waiting", "lead", "held"], ["nobody", "open", "-", "unsent"], ["-", "running", "lead", "plain"]]);
JS

echo "EVIDENCE-CLAIM holds"
