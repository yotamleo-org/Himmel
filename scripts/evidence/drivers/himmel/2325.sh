#!/usr/bin/env bash
# evidence: himmelctl's always-on wizard help, adopter-profile epilogue/summary, and docs/setup/new-machine.md promise no nonexistent OS hardening checklist and link the unattended-run docs supported today.
# not-shown: interactive TTY wizard prompt rendering (driven via adopter-profile exports and static checks on bin.js and docs/setup/new-machine.md)
# mutate: scripts/himmelctl/lib/adopter-profile.js::No OS-level machine-hardening checklist is published for
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/himmelctl/lib/adopter-profile.js ] || { echo "setup: adopter-profile.js absent"; exit 2; }
[ -f scripts/himmelctl/bin.js ] || { echo "setup: bin.js absent"; exit 2; }
[ -f docs/setup/new-machine.md ] || { echo "setup: new-machine.md absent"; exit 2; }

node -e '
const a = require("./scripts/himmelctl/lib/adopter-profile.js");
for (const plat of ["linux", "darwin"]) {
  const out = a.hardeningChecklistLines(plat).join("\n");
  if (!out.includes("himmelctl runs NO OS hardening steps")) {
    console.error("missing honest banner for " + plat); process.exit(1);
  }
  if (!out.includes("No OS-level machine-hardening checklist is published for \x27" + plat + "\x27.")) {
    console.error("missing honest no-checklist line for " + plat); process.exit(1);
  }
  for (const link of [
    "docs/setup/new-machine.md#4c-scheduler-backend\n",
    "docs/cadences.md",
    "docs/handover/afk-mode.md",
    "docs/setup/new-machine.md#86-telegram-bridge-onboarding",
  ]) {
    if (!out.includes(link)) { console.error("missing link " + link + " for " + plat); process.exit(1); }
  }
  if (/CHECKLIST ONLY|powercfg/.test(out)) {
    console.error("nonexistent checklist banner or powercfg leaked for " + plat); process.exit(1);
  }
}
const ptr = a.hardeningPointerLines().join("\n");
if (!ptr.includes("always-on hardening: skipped (you answered alwaysOn=no).") || !ptr.includes("no OS hardening checklist") || !ptr.includes("docs/setup/new-machine.md#4c-scheduler-backend)") || ptr.includes("to print the checklist")) {
  console.error("bad hardeningPointerLines:\n" + ptr); process.exit(1);
}
const na = a.hardeningNotAskedLines().join("\n");
if (!na.includes("always-on hardening: not asked") || !na.includes("docs/setup/new-machine.md#4c-scheduler-backend,") || na.includes("to print the checklist")) {
  console.error("bad hardeningNotAskedLines:\n" + na); process.exit(1);
}
const sum = a.summaryLines(a.buildSummary({ role: "adopter", scope: "project", vault: { mode: "none", path: "" }, handover: { mode: "inline", path: "" }, pluginSet: "lean", lanes: [], alwaysOn: true }, [], { derived: "x", dryRun: true })).join("\n");
if (sum.includes("run the checklist printed above") || !sum.includes("docs/setup/new-machine.md#4c-scheduler-backend,")) {
  console.error("bad buildSummary manual line:\n" + sum); process.exit(1);
}
' || fail "adopter-profile always-on output check failed"

if grep -qF 'print the unattended-run hardening checklist' scripts/himmelctl/bin.js; then
  fail "bin.js ALWAYS_ON_HELP still promises a nonexistent hardening checklist"
fi
if grep -qF 'Phase-6 steps: power profile' docs/setup/new-machine.md; then
  fail "docs/setup/new-machine.md still promises nonexistent Phase-6 power-profile steps"
fi
if grep -qF 'chooses the machine-hardening checklist' docs/setup/new-machine.md; then
  fail "docs/setup/new-machine.md still says Always-on chooses a machine-hardening checklist"
fi

grep -qF "yes: 'print the unattended-run setup note and doc links (himmelctl runs no OS hardening steps; see docs/setup/new-machine.md#4c-scheduler-backend and docs/handover/afk-mode.md)'," scripts/himmelctl/bin.js \
  || fail "bin.js ALWAYS_ON_HELP for yes is not the intended text"
grep -qF "no: 'skip the unattended-run note and print a one-line pointer instead'," scripts/himmelctl/bin.js \
  || fail "bin.js ALWAYS_ON_HELP for no is not the intended text"
grep -qF 'preset.alwaysOn, ALWAYS_ON_HELP)' scripts/himmelctl/bin.js || fail "bin.js no longer passes ALWAYS_ON_HELP to the question"
grep -qF -- '**Always-on** prints the unattended-run setup note with doc links' docs/setup/new-machine.md || fail "docs/setup/new-machine.md lost the Always-on bullet"
para=$(sed -n '/^- \*\*No OS hardening checklist is run or published\.\*\*/,/^$/p' docs/setup/new-machine.md)
for text in '([§4c](#4c-scheduler-backend))' '(../cadences.md)' '(../handover/afk-mode.md)' '(#86-telegram-bridge-onboarding)'; do
  grep -qF -- "$text" <<<"$para" || fail "the unattended-run paragraph lost: $text"
done
for text in '### 4c. Scheduler backend' '## 8.6. Telegram bridge onboarding'; do
  grep -qxF -- "$text" docs/setup/new-machine.md || fail "docs/setup/new-machine.md lost the heading: $text"
done
[ -f docs/cadences.md ] && [ -f docs/handover/afk-mode.md ] || fail "a linked page is missing"

echo "EVIDENCE-CLAIM holds"
