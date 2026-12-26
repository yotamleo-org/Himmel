#!/usr/bin/env bash
# evidence: the allowance reader counts a row only when its release's signed declaration verifies and names the version and the row carries a date; otherwise it answers unreadable (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/jira/src/release/allowance.ts::if (!Array.isArray(decl.value.versions)
# tools: bun
# not-shown: the operator verb and the ledger booking, which this change does not touch, and macOS and Windows (https://github.com/yotamleo-org/Himmel)
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-10603.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+w "$w" 2>/dev/null; rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const mod = (p: string) => import(pathToFileURL(resolve(`scripts/jira/src/release/${p}`)).href);
const { declare } = await mod("engine.ts");
const { readAllowance } = await mod("allowance.ts");
const { appendChain, loadKey } = await mod("ledger.ts");

// declare is an operator act, so it gets a made-up process tree with no agent in it
function tree(base: string) {
  const proc = join(base, "proc");
  const uid = process.getuid?.() ?? 0;
  const chain: Array<[number, number, number]> = [[300, 200, uid], [200, 100, uid], [100, 1, uid], [1, 0, 0]];
  for (const [pid, ppid, u] of chain) {
    mkdirSync(join(proc, String(pid)), { recursive: true });
    writeFileSync(join(proc, String(pid), "status"), `Name:\tx\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(proc, String(pid), "environ"), "PATH=/usr/bin\0");
    writeFileSync(join(proc, String(pid), "cmdline"), "bash\0-l\0");
  }
  mkdirSync(join(proc, "300", "ns"), { recursive: true });
  symlinkSync("pid:[4026531836]", join(proc, "300", "ns", "pid"));
  symlinkSync("user:[4026531837]", join(proc, "300", "ns", "user"));
  symlinkSync("300", join(proc, "self"));
  writeFileSync(join(proc, "host-ns"), "pid:[4026531836] user:[4026531837]\n");
  return { procRoot: proc, hostNsPath: join(proc, "host-ns") };
}

function release(name: string, versions: string[], ts: string) {
  const base = join(root, name);
  const env = { HIMMEL_RELEASE_STATE_DIR: join(base, "release"), HIMMEL_RELEASE_KEY_DIR: join(base, "keys") };
  const dir = join(base, "release", "R1");
  const keyPath = join(base, "keys", "R1.key");
  declare(
    { release: "R1", dir, keyPath, env: {}, jira: {}, now: () => new Date("2026-11-26T09:00:00.000Z"), mirrorRoot: null, ...tree(base) },
    { project: "HIMMEL", versions, decision: "106", verbatim: "declared", mode: "observe" },
  );
  appendChain(join(dir, "operator.jsonl"), loadKey(keyPath), { id: "O-R1-0002", kind: "allowance", ts, decision: "1", version: "v1.1.3", usd: "60.000000", proofs: ["ACME-1"] });
  return { vars: env, dir };
}

const results: boolean[] = [];
function stateOf(env: object): string {
  try {
    return readAllowance("v1.1.3", env).state;
  } catch {
    return "threw";
  }
}
function check(name: string, env: object, want: string) {
  const got = stateOf(env);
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
TS

bun "$w/check.ts" "$w" > "$w/out" 2> "$w/err"
rc=$?
grep -E '^(ok  |FAIL) ' "$w/out"
[ "$(grep -cE '^(ok  |FAIL) ' "$w/out")" -eq 4 ] || { echo "setup: the four cases did not all run, bun ended with $rc"; exit 2; }
[ "$rc" -eq 0 ] || fail "the allowance reader counts a row it should refuse, or refuses a good one"
echo "EVIDENCE-CLAIM holds"
exit 0
