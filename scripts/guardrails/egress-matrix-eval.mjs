#!/usr/bin/env node
// egress-matrix-eval.mjs - CLI wrapper over the egress-matrix reference
// semantics for shell consumers, and an importable evaluator for in-process ones.
//
// Reuses the SAME first-match-wins evaluation as the reference evaluate() in
// test-egress-matrix.mjs: iterate `rules`, '*' wildcards, then `default`.
// Unlike that helper (which collapses allow+log -> allow for its invariant
// asserts), THIS wrapper PRESERVES the distinction the fence needs:
//   allow       -> permitted, no ledger
//   allow+log   -> permitted, ledger obligation
//   conditional -> permitted ONLY if the caller verifies the rule condition
//   deny        -> refused (pending-operator and any UNKNOWN verdict fail closed)
// No rule match returns `default` (asserted "deny" by the matrix test).
//
// Exports: loadMatrix(path?) reads the matrix (default: egress-matrix.json beside
// this file); evaluate(matrix, corpus, provider, purpose) returns {verdict, note};
// evaluateOnStation(matrix, corpus, provider, purpose, home?) resolves station
// grants; stationHome(env, baseUrl, passwdHome?) selects the trust-root home.
//
// Usage: node egress-matrix-eval.mjs <corpus> <provider> <purpose>
// Prints ONE line to stdout: "<verdict>\t<note>". Exit 0 on a clean
// evaluation, 2 on bad args / unreadable matrix (caller fails closed).
import { closeSync, constants, fstatSync, lstatSync, openSync, readFileSync, readSync, realpathSync } from "node:fs";
import os from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

const GOOGLE_PRIVATE_GRANT = "egress.google_private_corpora_ok";
const MAX_CONFIG_BYTES = 4 * 1024 * 1024;
const LOOPBACK_SEAM_RE = /^http:\/\/127\.0\.0\.1:([1-9][0-9]{0,4})(\/[A-Za-z0-9._~/-]*)?$/;

const isPlainObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const hasOwn = (o, k) => Object.prototype.hasOwnProperty.call(o, k);

function defaultPasswdHome() {
  try {
    return os.userInfo().homedir;
  } catch {
    return "";
  }
}

function isLoopbackSeam(baseUrl) {
  if (typeof baseUrl !== "string") return false;
  const match = LOOPBACK_SEAM_RE.exec(baseUrl);
  if (!match) return false;
  const port = Number(match[1]);
  if (!Number.isInteger(port) || port < 1 || port > 65535) return false;
  const rawPath = match[2] || "";
  if (rawPath.split("/").some((seg) => seg === "." || seg === "..")) return false;
  try {
    const parsed = new URL(baseUrl);
    if (parsed.protocol !== "http:" || parsed.hostname !== "127.0.0.1") return false;
    if (parsed.port !== match[1] && !(match[1] === "80" && parsed.port === "")) return false;
    if (parsed.username !== "" || parsed.password !== "" || parsed.search !== "" || parsed.hash !== "") return false;
    return true;
  } catch {
    return false;
  }
}

export function stationHome(env, baseUrl, passwdHome = defaultPasswdHome()) {
  if (isLoopbackSeam(baseUrl)) {
    return env !== null && typeof env === "object" && typeof env.HOME === "string" ? env.HOME : "";
  }
  return passwdHome;
}

export function loadMatrix(path = join(dirname(fileURLToPath(import.meta.url)), "egress-matrix.json")) {
  return JSON.parse(readFileSync(path, "utf8"));
}

function firstMatch(m, c, p, u) {
  for (const r of m.rules) {
    const hit =
      (r.corpus === "*" || r.corpus === c) &&
      (r.provider === "*" || r.provider === p) &&
      (r.purpose === "*" || r.purpose === u);
    if (!hit) continue;
    const verdict =
      r.verdict === "allow" ? "allow" :
      r.verdict === "allow+log" ? "allow+log" :
      r.verdict === "conditional" ? "conditional" :
      "deny";
    return { verdict, note: r.why || r.condition || "", rule: r };
  }
  return { verdict: m.default, note: "default (no rule matched)", rule: null };
}

export function evaluate(m, c, p, u) {
  const { verdict, note } = firstMatch(m, c, p, u);
  return { verdict, note };
}

function readBoundedUtf8(fd) {
  const cap = MAX_CONFIG_BYTES + 1;
  const buf = Buffer.allocUnsafe(65536);
  const chunks = [];
  let total = 0;
  for (;;) {
    const n = readSync(fd, buf, 0, Math.min(buf.length, cap - total), total);
    if (n <= 0) break;
    chunks.push(Buffer.from(buf.subarray(0, n)));
    total += n;
    if (total > MAX_CONFIG_BYTES) return null;
  }
  return Buffer.concat(chunks, total).toString("utf8");
}

function checkGooglePrivateGrant(home) {
  if (typeof home !== "string" || home.length === 0 || !isAbsolute(home) || home.includes("\0")) {
    return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied: invalid home path` };
  }
  const dir = join(home, ".himmel");
  const cfgPath = join(dir, "config.json");
  let fd = -1;
  try {
    const dirStat = lstatSync(dir);
    if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) {
      return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
    }
    const fileStat = lstatSync(cfgPath);
    if (fileStat.isSymbolicLink() || !fileStat.isFile()) {
      return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
    }
    fd = openSync(cfgPath, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
    const openStat = fstatSync(fd);
    if (!openStat.isFile() || openStat.size > MAX_CONFIG_BYTES) {
      return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
    }
    const raw = readBoundedUtf8(fd);
    if (raw === null) {
      return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
    }
    const parsed = JSON.parse(raw);
    if (
      isPlainObject(parsed) &&
      hasOwn(parsed, "egress") &&
      isPlainObject(parsed.egress) &&
      hasOwn(parsed.egress, "google_private_corpora_ok") &&
      parsed.egress.google_private_corpora_ok === true
    ) {
      return { granted: true, note: "" };
    }
  } catch {
    return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
  } finally {
    if (fd >= 0) {
      try { closeSync(fd); } catch {}
    }
  }
  return { granted: false, note: `station grant ${GOOGLE_PRIVATE_GRANT} denied in ${cfgPath}` };
}

export function evaluateOnStation(m, c, p, u, home) {
  const { verdict, note, rule } = firstMatch(m, c, p, u);
  if (verdict !== "conditional" || !rule || !hasOwn(rule, "grant")) {
    return { verdict, note };
  }
  if (rule.grant !== GOOGLE_PRIVATE_GRANT) {
    return { verdict: "deny", note: "unrecognized station grant" };
  }
  const resolvedHome = home === undefined ? defaultPasswdHome() : home;
  const res = checkGooglePrivateGrant(resolvedHome);
  if (res.granted) {
    return { verdict: "allow+log", note };
  }
  return { verdict: "deny", note: res.note };
}

function main() {
  const [corpus, provider, purpose] = process.argv.slice(2);
  if (!corpus || !provider || !purpose) {
    process.stderr.write("egress-matrix-eval: need <corpus> <provider> <purpose>\n");
    process.exit(2);
  }

  let m;
  try {
    m = loadMatrix();
  } catch (e) {
    process.stderr.write(`egress-matrix-eval: cannot read matrix: ${e?.message ?? e}\n`);
    process.exit(2);
  }

  const { verdict, note } = evaluate(m, corpus, provider, purpose);
  process.stdout.write(`${verdict}\t${note}\n`);
}

// Real paths on both sides: a caller may reach this file through a symlinked dir,
// and node reports the main module's real path in import.meta.url.
function invokedAsScript() {
  try {
    return Boolean(process.argv[1]) && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}

if (invokedAsScript()) main();
