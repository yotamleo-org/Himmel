#!/usr/bin/env bash
# evidence: a paper with a later critic return on another paper of the ticket still refuses the signing proof, and gets it once that return is named with path and sha256; a return that read the signed paper cannot be named
# verify: fix
# tools: bun
# mutate: scripts/telegram/chief-route.ts::if (signed.some(h => papers.includes(h) || plain.includes(h))) throw own();
set -u
# not-shown: a real signature in the release ledger, its chief marker and its printed lines (https://bun.sh/docs/cli/run runs the signing verifier itself on a scratch paper)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

repo="$PWD"
[ -f "$repo/scripts/telegram/testlib-capped-fold.ts" ] || setup "no fixture builder in the checkout"
command -v bun >/dev/null || setup "no bun"
w="$(mktemp -d "${TMPDIR:?}/ev-13529.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.ts" <<'TS' || setup "cannot write the probe"
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, realpathSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

const [repo, scratch] = process.argv.slice(2);
const run = (script: string, args: string[], input?: string) => spawnSync(process.execPath, [join(repo, "scripts/telegram", script), ...args], { encoding: "utf8", input });
const built = run("testlib-capped-fold.ts", [], JSON.stringify({ scratchRoot: realpathSync(scratch), builder: "group" }));
if (built.status !== 0) { console.log(built.stderr); process.exit(2); }
const f = JSON.parse(built.stdout);
const last = (kind: string) => f.verdicts.filter((p: string) => p.includes(`.critic-${kind}-r`)).at(-1);
const sha = (path: string) => createHash("sha256").update(readFileSync(path)).digest("hex");
const fold = (...named: string[]) => run("chief-route.ts", ["capped-fold", "--keys", [...f.keys].sort().join(","), "--spec", f.spec, "--plan", f.plan,
  "--spec-return", last("spec"), "--plan-return", last("plan"), ...named.flatMap((path) => ["--read-return", `${path}=${sha(path)}`])]);
if (fold().status !== 0) { console.log(fold().stderr); process.exit(2); }

const paper = join(dirname(f.spec), `${f.anchor}-later.md`);
const back = `${paper}.critic-spec-r6.md`;
writeFileSync(paper, "a later version\n");
let good = true;
const row = (what: string, wanted: string, ...named: string[]) => {
  const got = fold(...named);
  const answer = got.status === 0 ? "proof given" : /read the paper being signed/.test(got.stderr) ? "refused, it read the signed paper" : /unaccounted latest return/.test(got.stderr) ? "refused, unaccounted" : "refused";
  console.log(`${what}: ${answer}`);
  if (answer !== wanted) good = false;
};
writeFileSync(back, `Reviewed: spec ${sha(paper)}\n\nSPEC FINDINGS 1\n`);
row("a later return on another paper, not named", "refused, unaccounted");
row("the same return, named", "proof given", back);
writeFileSync(back, `Reviewed: spec ${sha(f.spec)}\n\nSPEC FINDINGS 1\n`);
row("a later return that read the signed paper, named", "refused, it read the signed paper", back);
process.exit(good ? 0 : 1);
TS

bun "$w/probe.ts" "$repo" "$w" >"$w/probe.log" 2>&1
rc=$?
[ "$rc" -ne 2 ] || setup "the fixture paper gets no proof"
[ "$rc" -eq 0 ] || fail "naming a later return did not decide whether the paper gets its proof"
cat "$w/probe.log"
echo "EVIDENCE-CLAIM holds"
