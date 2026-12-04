import { createHash, createPrivateKey, createPublicKey, generateKeyPairSync, sign as edSign, verify as edVerify, type KeyObject } from "node:crypto";
import fs, { constants } from "node:fs";
import { basename, dirname, join } from "node:path";
import { configDir } from "./ids";

export const DOMAIN_TAG = "himmel-peer-env-v2\n";
export const STATION_KEY = "station.ed25519";
export const STATION_PQ_KEY = "station.mldsa44";
export const NEXT_KEY = "station.ed25519.next";
export const NEXT_PQ_KEY = "station.mldsa44.next";
export const KEY_OVERLAP_S = 30 * 86400;
export const PQ_PUB_BYTES = 1312;
export const PQ_SIG_BYTES = 2420;
export const PQ_SIG_B64U_LEN = 3227;

export type TheirKey = { id: string; pub: string; pqPub: string; addedAt: string };

const SPKI_ED25519_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const SPKI_MLDSA44_PREFIX = Buffer.from("30820532300b06096086480165030403110382052100", "hex");

export function signedBytes(line2: string, line3: string): Uint8Array {
  return Buffer.from(`${DOMAIN_TAG}${line2}\n${line3}`, "utf8");
}

export function pqKeyPathOf(keyPath: string): string {
  return join(dirname(keyPath), basename(keyPath).endsWith(".next") ? NEXT_PQ_KEY : STATION_PQ_KEY);
}

function readKeyFile(path: string): KeyObject {
  const fd = fs.openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.uid !== process.getuid!() || (st.mode & 0o777) !== 0o600) throw new Error("the station key must be a regular file owned by you, mode 0600");
    return createPrivateKey(fs.readFileSync(fd));
  } finally { fs.closeSync(fd); }
}

const rawPub = (key: KeyObject): Buffer => (createPublicKey(key).export({ format: "der", type: "spki" }) as Buffer).subarray(-32);
const rawPqPub = (key: KeyObject): Buffer => {
  const der = createPublicKey(key).export({ format: "der", type: "spki" }) as Buffer;
  if (der.length !== SPKI_MLDSA44_PREFIX.length + PQ_PUB_BYTES || !der.subarray(0, SPKI_MLDSA44_PREFIX.length).equals(SPKI_MLDSA44_PREFIX)) {
    throw new Error("station PQ key is not ML-DSA-44");
  }
  return der.subarray(SPKI_MLDSA44_PREFIX.length);
};

export const pubB64Of = (key: KeyObject): string => rawPub(key).toString("base64");
export const pqPubB64Of = (key: KeyObject): string => rawPqPub(key).toString("base64");

export function publicKeyOf(keyPath: string): string {
  return pubB64Of(readKeyFile(keyPath));
}

export function pqPublicKeyOf(pqKeyPath: string): string {
  return pqPubB64Of(readKeyFile(pqKeyPath));
}

export function canonicalPqKey(pqPub: string): boolean {
  if (!/^[A-Za-z0-9+/]{1750}==$/.test(pqPub)) return false;
  const raw = Buffer.from(pqPub, "base64");
  if (raw.length !== PQ_PUB_BYTES || raw.toString("base64") !== pqPub) return false;
  try {
    createPublicKey({ key: Buffer.concat([SPKI_MLDSA44_PREFIX, raw]), format: "der", type: "spki" });
    return true;
  } catch { return false; }
}

const digest = (pubB64: string, pqPubB64: string): string =>
  createHash("sha256").update(Buffer.from(pubB64, "base64")).update(Buffer.from(pqPubB64, "base64")).digest("hex");
export const keyId = (pubB64: string, pqPubB64: string): string => digest(pubB64, pqPubB64).slice(0, 8);
export const legacyKeyId = (pubB64: string): string => createHash("sha256").update(Buffer.from(pubB64, "base64")).digest("hex").slice(0, 8);
export const fingerprint = (pubB64: string, pqPubB64: string): string => digest(pubB64, pqPubB64).slice(0, 20).replace(/(.{4})(?=.)/g, "$1 ");

function b64uBytes(part: string, expectedChars: number, expectedBytes: number): Buffer | null {
  if (part.length !== expectedChars || !/^[A-Za-z0-9_-]+$/.test(part)) return null;
  const b = Buffer.from(part, "base64url");
  return b.length === expectedBytes && b.toString("base64url") === part ? b : null;
}

export function sign(line2: string, line3: string, keyPath: string, pqKeyPath: string = pqKeyPathOf(keyPath)): string {
  const bytes = signedBytes(line2, line3);
  const ed = edSign(null, bytes, readKeyFile(keyPath)).toString("base64url");
  const pq = edSign(null, bytes, readKeyFile(pqKeyPath)).toString("base64url");
  return `${ed}.${pq}`;
}

export function verify(line2: string, line3: string, sig: string, pubB64: string, pqPubB64: string): boolean {
  try {
    const parts = sig.split(".");
    if (parts.length !== 2) return false;
    const edSig = b64uBytes(parts[0], 86, 64);
    const pqSig = b64uBytes(parts[1], PQ_SIG_B64U_LEN, PQ_SIG_BYTES);
    if (!edSig || !pqSig) return false;
    const rawEd = Buffer.from(pubB64, "base64");
    const rawPq = Buffer.from(pqPubB64, "base64");
    if (rawEd.length !== 32 || rawEd.toString("base64") !== pubB64) return false;
    if (rawPq.length !== PQ_PUB_BYTES || rawPq.toString("base64") !== pqPubB64) return false;
    const edPub = createPublicKey({ key: Buffer.concat([SPKI_ED25519_PREFIX, rawEd]), format: "der", type: "spki" });
    const pqPub = createPublicKey({ key: Buffer.concat([SPKI_MLDSA44_PREFIX, rawPq]), format: "der", type: "spki" });
    const bytes = signedBytes(line2, line3);
    const edOk = edVerify(null, bytes, edPub, edSig);
    const pqOk = edVerify(null, bytes, pqPub, pqSig);
    return edOk && pqOk;
  } catch { return false; }
}

export type KeyInfo = { id: string; pub: string; pqPub: string; fingerprint: string };
const infoOf = (path: string, pqPath: string): KeyInfo => {
  const pub = publicKeyOf(path), pqPub = pqPublicKeyOf(pqPath);
  return { id: keyId(pub, pqPub), pub, pqPub, fingerprint: fingerprint(pub, pqPub) };
};

function createKeyFile(path: string, alg: "ed25519" | "ml-dsa-44"): void {
  const { privateKey } = generateKeyPairSync(alg as any);
  const fd = fs.openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
  try {
    fs.writeFileSync(fd, privateKey.export({ format: "pem", type: "pkcs8" }));
  } catch (e) {
    try { fs.closeSync(fd); } catch {}
    fs.rmSync(path, { force: true });
    throw e;
  }
  fs.closeSync(fd);
}

function createKeyPairFiles(edPath: string, pqPath: string): void {
  createKeyFile(edPath, "ed25519");
  try {
    createKeyFile(pqPath, "ml-dsa-44");
  } catch (e) {
    fs.rmSync(edPath, { force: true });
    throw e;
  }
}

export function keygen(dir: string = configDir()): KeyInfo {
  const path = join(dir, STATION_KEY), pqPath = join(dir, STATION_PQ_KEY);
  createKeyPairFiles(path, pqPath);
  return infoOf(path, pqPath);
}

export function keygenRotate(dir: string = configDir()): KeyInfo {
  if (!fs.existsSync(join(dir, STATION_KEY)) || !fs.existsSync(join(dir, STATION_PQ_KEY))) throw new Error("no station key yet; run keygen first");
  const path = join(dir, NEXT_KEY), pqPath = join(dir, NEXT_PQ_KEY);
  createKeyPairFiles(path, pqPath);
  return infoOf(path, pqPath);
}

export function keygenActivate(dir: string = configDir()): KeyInfo {
  const next = join(dir, NEXT_KEY), nextPq = join(dir, NEXT_PQ_KEY);
  if (!fs.existsSync(next) || !fs.existsSync(nextPq)) throw new Error("no next key; run keygen --rotate first");
  const info = infoOf(next, nextPq);
  const cur = join(dir, STATION_KEY), curPq = join(dir, STATION_PQ_KEY), bak = join(dir, `${STATION_KEY}.bak`);
  const hadCur = fs.existsSync(cur);
  if (hadCur) {
    fs.rmSync(bak, { force: true });
    fs.linkSync(cur, bak);
  }
  try {
    fs.renameSync(next, cur);
  } catch (e) {
    const rollbackErrors: string[] = [];
    if (hadCur) {
      try { fs.rmSync(bak, { force: true }); } catch (re) { rollbackErrors.push(re instanceof Error ? re.message : String(re)); }
    }
    if (rollbackErrors.length) throw new Error(`keygenActivate failed (${e instanceof Error ? e.message : String(e)}); rollback failed: ${rollbackErrors.join("; ")}`);
    throw e;
  }
  try {
    fs.renameSync(nextPq, curPq);
  } catch (e) {
    const rollbackErrors: string[] = [];
    if (hadCur) {
      try { fs.linkSync(cur, next); } catch (re) { rollbackErrors.push(re instanceof Error ? re.message : String(re)); }
      try { fs.renameSync(bak, cur); } catch (re) { rollbackErrors.push(re instanceof Error ? re.message : String(re)); }
    } else {
      try { fs.renameSync(cur, next); } catch (re) { rollbackErrors.push(re instanceof Error ? re.message : String(re)); }
    }
    if (rollbackErrors.length) throw new Error(`keygenActivate failed (${e instanceof Error ? e.message : String(e)}); rollback failed: ${rollbackErrors.join("; ")}`);
    throw e;
  }
  if (hadCur) fs.rmSync(bak, { force: true });
  return info;
}

export function currentSigningKey(dir: string = configDir()): { id: string; path: string; pqPath: string } {
  const path = join(dir, STATION_KEY), pqPath = join(dir, STATION_PQ_KEY);
  try { return { id: keyId(publicKeyOf(path), pqPublicKeyOf(pqPath)), path, pqPath }; } catch { throw new Error("no usable station key; run setup.ts keygen"); }
}

export function liveKeys(keys: TheirKey[], nowS: number): TheirKey[] {
  const at = (k: TheirKey) => Date.parse(k.addedAt) / 1000;
  return keys.filter(k => !keys.some(s => s !== k && at(s) > at(k) && nowS >= at(s) + KEY_OVERLAP_S));
}
