#!/usr/bin/env bash
# evidence: a where-are-we read whose leftover grandchild keeps the output open ends before the outer deadline
# verify: fix
# mutate: scripts/where-are-we/lib/runtime.mjs::...options, timeout: Math.ceil(
# not-shown: the real Rust timeout (a stand-in kills only its direct child, as that one does), the GitHub and Jira reads, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-14556.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin" || setup "no folder"
cat > "$work/bin/timeout" <<'SH'
#!/bin/sh
[ "$1" = --version ] && exit 0
shift 3
"$@" & pid=$!
sleep 1
kill -KILL "$pid"
exit 137
SH
chmod +x "$work/bin/timeout" || setup "no stand-in"
cat > "$work/read.mjs" <<'JS'
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
const { createBudget } = await import(pathToFileURL(resolve(process.argv[2], "scripts/where-are-we/lib/runtime.mjs")).href);
const began = Date.now();
const budget = createBudget({ deadlineAt: began + 1000, outerDeadlineAt: began + 1600 });
let failed = false;
try { budget.run("/bin/sh", ["-c", "sleep 5; :"], { encoding: "utf8" }); } catch { failed = true; }
if (!failed) { console.log("the held read did not fail"); process.exit(1); }
const inTime = Date.now() - began < 1600;
console.log(`held read failed, ended before the outer deadline: ${inTime ? "yes" : "no"}`);
process.exit(inTime ? 0 : 1);
JS

PATH="$work/bin:$PATH" node "$work/read.mjs" "$ROOT" || no "the held read did not end before the outer deadline"
echo "EVIDENCE-CLAIM holds"
