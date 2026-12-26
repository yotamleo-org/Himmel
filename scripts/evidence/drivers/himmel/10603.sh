#!/usr/bin/env bash
# evidence: the allowance reader counts a row only when its release's signed declaration verifies and names the version and the row carries a date; otherwise it answers unreadable (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/jira/src/release/allowance.ts::if (!Array.isArray(decl.value.versions)
# tools: bun
# not-shown: the operator verb, the ledger booking and the declare command, which this change does not touch (the script signs its made-up releases itself), and macOS and Windows (https://github.com/yotamleo-org/Himmel)
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-10603.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+w "$w" 2>/dev/null; rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.mjs" <<'JS'
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const mod = (p) => import(pathToFileURL(resolve("scripts/jira/src/release", p)).href);
const { readAllowance } = await mod("allowance.ts");
const { appendChain, contentSha, mintKey, writeSigned } = await mod("ledger.ts");

// the signed release.json and the row that names it, as the declare command writes them, then one allowance row
function release(name, versions, ts) {
  const base = join(root, name);
  const dir = join(base, "release", "R1");
  mkdirSync(dir, { recursive: true });
  const key = mintKey(join(base, "keys", "R1.key"));
  const decl = { release: "R1", project: "HIMMEL", versions, mode: "observe" };
  const rows = join(dir, "operator.jsonl");
  writeSigned(join(dir, "release.json"), key, decl);
  appendChain(rows, key, { id: "O-R1-0001", kind: "declare", ts: "2026-11-26T09:00:00.000Z", decision: "106", file: "release.json", sha: contentSha(decl) });
  appendChain(rows, key, { id: "O-R1-0002", kind: "allowance", ts, decision: "1", version: "v1.1.3", usd: "60.000000", proofs: ["ACME-1"] });
  return { vars: { HIMMEL_RELEASE_STATE_DIR: join(base, "release"), HIMMEL_RELEASE_KEY_DIR: join(base, "keys") }, dir };
}

const results = [];
function check(name, env, want) {
  const got = readAllowance("v1.1.3", env).state;
  results.push(got === want);
  console.log(`${got === want ? "ok  " : "FAIL"} ${name}: ${got}`);
}

const at = "2026-11-26T10:00:00.000Z";
check("a declared, dated row is valid", release("good", ["v1.1.3"], at).vars, "valid");

const unverified = release("unverified", ["v1.1.3"], at);
writeFileSync(join(unverified.dir, "release.json"), "{}\n");
check("a release.json that does not verify is unreadable", unverified.vars, "unreadable");

check("a version the release does not declare is unreadable", release("undeclared", ["v1.1.4"], at).vars, "unreadable");
check("a row with no date is unreadable", release("undated", ["v1.1.3"], "unknown").vars, "unreadable");

process.exit(results.every(Boolean) ? 0 : 1);
JS

bun "$w/check.mjs" "$w" > "$w/out" 2> "$w/err"
rc=$?
grep -E '^(ok  |FAIL) ' "$w/out"
[ "$(grep -cE '^(ok  |FAIL) ' "$w/out")" -eq 4 ] || {
  echo "setup: the four cases did not all run, bun ended with $rc"
  grep -iE 'panic|error' "$w/err" | sed 's#[^ ]*/##g' | cut -c1-160 | head -3
  exit 2
}
[ "$rc" -eq 0 ] || fail "the allowance reader counts a row it should refuse, or refuses a good one"
echo "EVIDENCE-CLAIM holds"
exit 0
