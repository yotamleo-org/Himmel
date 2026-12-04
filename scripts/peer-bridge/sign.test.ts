import { afterEach, beforeEach, expect, spyOn, test } from "bun:test";
import fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { NEXT_KEY, NEXT_PQ_KEY, PQ_PUB_BYTES, PQ_SIG_B64U_LEN, STATION_KEY, STATION_PQ_KEY, canonicalPqKey, currentSigningKey, fingerprint, keyId, keygen, keygenActivate, keygenRotate, liveKeys, pqPublicKeyOf, publicKeyOf, sign, signedBytes, verify } from "./sign";

let dir: string;
beforeEach(() => { dir = fs.mkdtempSync(join(tmpdir(), "peer-sign-")); fs.chmodSync(dir, 0o700); });
afterEach(() => { fs.rmSync(dir, { recursive: true, force: true }); });

const L2 = "#env:v2 k=0123abcd id=89abcdef";
const L3 = '{"v":2,"msg":"89abcdef"}';

test("hybrid sign then verify round-trips, and flipping either Ed25519 or ML-DSA-44 signature fails", () => {
  const k = keygen(dir);
  const sig = sign(L2, L3, join(dir, STATION_KEY));
  expect(sig).toMatch(new RegExp(`^[A-Za-z0-9_-]{86}\\.[A-Za-z0-9_-]{${PQ_SIG_B64U_LEN}}$`));
  expect(canonicalPqKey(k.pqPub)).toBe(true);
  expect(verify(L2, L3, sig, k.pub, k.pqPub)).toBe(true);
  const [edPart, pqPart] = sig.split(".");
  const flip = (s: string, at: number) => s.slice(0, at) + (s[at] === "A" ? "B" : "A") + s.slice(at + 1);
  expect(verify(L2, L3, `${flip(edPart, 5)}.${pqPart}`, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, `${edPart}.${flip(pqPart, 50)}`, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, edPart, k.pub, k.pqPub)).toBe(false);
});

test("a flipped byte in line 2 or line 3 fails", () => {
  const k = keygen(dir);
  const sig = sign(L2, L3, join(dir, STATION_KEY));
  expect(verify(L2.replace("abcd", "abce"), L3, sig, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3.replace("89", "88"), sig, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3 + " ", sig, k.pub, k.pqPub)).toBe(false);
});

test("another key fails, including swapping only one half of the hybrid pair", () => {
  const a = fs.mkdtempSync(join(tmpdir(), "peer-sign-a-"));
  try {
    const first = keygen(dir);
    const other = keygen(a);
    const sig = sign(L2, L3, join(dir, STATION_KEY));
    expect(verify(L2, L3, sig, other.pub, other.pqPub)).toBe(false);
    expect(verify(L2, L3, sig, first.pub, other.pqPub)).toBe(false);
    expect(verify(L2, L3, sig, other.pub, first.pqPub)).toBe(false);
  } finally { fs.rmSync(a, { recursive: true, force: true }); }
});

test("signing line 3 alone does not verify: the domain tag and line 2 are bound", () => {
  const k = keygen(dir);
  const sig = sign(L2, L3, join(dir, STATION_KEY));
  expect(verify("", L3, sig, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2.replace("id=89abcdef", "id=89abcde0"), L3, sig, k.pub, k.pqPub)).toBe(false);
  expect(Buffer.from(signedBytes(L2, L3)).toString()).toBe(`himmel-peer-env-v2\n${L2}\n${L3}`);
});

test("a malformed signature or key is false, never a throw", () => {
  const k = keygen(dir);
  const sig = sign(L2, L3, join(dir, STATION_KEY));
  expect(verify(L2, L3, sig.slice(1), k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, sig + "A", k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, sig.replace(/.$/, "+"), k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, sig, "not base64!", k.pqPub)).toBe(false);
  expect(verify(L2, L3, sig, k.pub, "not base64!")).toBe(false);
  expect(verify(L2, L3, sig, Buffer.alloc(31).toString("base64"), k.pqPub)).toBe(false);
  expect(verify(L2, L3, sig, k.pub, Buffer.alloc(PQ_PUB_BYTES - 1).toString("base64"))).toBe(false);
  expect(verify(L2, L3, "", k.pub, k.pqPub)).toBe(false);
});

test("a re-spelled signature (non-canonical trailing bits) is not a second valid line 4", () => {
  const k = keygen(dir);
  const sig = sign(L2, L3, join(dir, STATION_KEY));
  const [ed, pq] = sig.split(".");
  const alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
  const altEd = ed.slice(0, 85) + alpha[alpha.indexOf(ed[85]) ^ 1];
  const altPq = pq.slice(0, PQ_SIG_B64U_LEN - 1) + alpha[alpha.indexOf(pq[PQ_SIG_B64U_LEN - 1]) ^ 1];
  expect(verify(L2, L3, `${altEd}.${pq}`, k.pub, k.pqPub)).toBe(false);
  expect(verify(L2, L3, `${ed}.${altPq}`, k.pub, k.pqPub)).toBe(false);
});

test("both key files are 0600 and a second keygen refuses (O_EXCL)", () => {
  keygen(dir);
  const path = join(dir, STATION_KEY), pqPath = join(dir, STATION_PQ_KEY);
  expect(fs.statSync(path).mode & 0o777).toBe(0o600);
  expect(fs.statSync(pqPath).mode & 0o777).toBe(0o600);
  expect(() => keygen(dir)).toThrow();
  expect(currentSigningKey(dir).id).toBe(keyId(publicKeyOf(path), pqPublicKeyOf(pqPath)));
});

test("a key file that is not 0600 is not used", () => {
  const k = keygen(dir);
  fs.chmodSync(join(dir, STATION_KEY), 0o640);
  expect(() => sign(L2, L3, join(dir, STATION_KEY))).toThrow();
  expect(() => currentSigningKey(dir)).toThrow();
  fs.chmodSync(join(dir, STATION_KEY), 0o600);
  fs.chmodSync(join(dir, STATION_PQ_KEY), 0o640);
  expect(() => sign(L2, L3, join(dir, STATION_KEY))).toThrow();
  expect(() => currentSigningKey(dir)).toThrow();
  expect(k.id).toMatch(/^[0-9a-f]{8}$/);
});

test("keygen prints an 8-hex id and a fingerprint of 20 hex in groups of four binding both keys", () => {
  const k = keygen(dir);
  expect(k.id).toBe(keyId(k.pub, k.pqPub));
  expect(Buffer.from(k.pub, "base64").length).toBe(32);
  expect(Buffer.from(k.pqPub, "base64").length).toBe(PQ_PUB_BYTES);
  expect(k.fingerprint).toMatch(/^[0-9a-f]{4}( [0-9a-f]{4}){4}$/);
  expect(fingerprint(k.pub, k.pqPub)).toBe(k.fingerprint);
  expect(fingerprint(k.pub, Buffer.alloc(PQ_PUB_BYTES, 1).toString("base64"))).not.toBe(k.fingerprint);
});

test("--rotate leaves the old key signing; --activate switches and deletes both next files", () => {
  const first = keygen(dir);
  const next = keygenRotate(dir);
  expect(next.id).not.toBe(first.id);
  expect(fs.statSync(join(dir, NEXT_KEY)).mode & 0o777).toBe(0o600);
  expect(fs.statSync(join(dir, NEXT_PQ_KEY)).mode & 0o777).toBe(0o600);
  expect(currentSigningKey(dir).id).toBe(first.id);
  expect(verify(L2, L3, sign(L2, L3, currentSigningKey(dir).path), first.pub, first.pqPub)).toBe(true);
  expect(() => keygenRotate(dir)).toThrow();

  const active = keygenActivate(dir);
  expect(active.id).toBe(next.id);
  expect(currentSigningKey(dir).id).toBe(next.id);
  expect(fs.existsSync(join(dir, NEXT_KEY))).toBe(false);
  expect(fs.existsSync(join(dir, NEXT_PQ_KEY))).toBe(false);
  expect(verify(L2, L3, sign(L2, L3, currentSigningKey(dir).path), next.pub, next.pqPub)).toBe(true);
  expect(verify(L2, L3, sign(L2, L3, currentSigningKey(dir).path), first.pub, first.pqPub)).toBe(false);
  expect(() => keygenActivate(dir)).toThrow();
});

test("--rotate needs a key to rotate", () => {
  expect(() => keygenRotate(dir)).toThrow();
});

test("a key in theirs.keys ages out 30 days after its successor was added", () => {
  const day = 86400;
  const t0 = Date.parse("2026-11-01T00:00:00Z") / 1000;
  const old = { id: "00000001", pub: "a", pqPub: "pa", addedAt: "2026-11-01T00:00:00Z" };
  const fresh = { id: "00000002", pub: "b", pqPub: "pb", addedAt: "2026-11-10T00:00:00Z" };
  const ids = (ks: typeof old[], now: number) => liveKeys(ks, now).map(k => k.id);
  expect(ids([old], t0 + 400 * day)).toEqual(["00000001"]);
  expect(ids([old, fresh], t0 + 20 * day)).toEqual(["00000001", "00000002"]);
  expect(ids([old, fresh], t0 + 9 * day + 30 * day - 1)).toEqual(["00000001", "00000002"]);
  expect(ids([old, fresh], t0 + 9 * day + 30 * day)).toEqual(["00000002"]);
  expect(ids([fresh, old], t0 + 100 * day)).toEqual(["00000002"]);
});

test("keygenActivate rolls back to the original key pair without unlinking current when the second rename fails", () => {
  const first = keygen(dir);
  const next = keygenRotate(dir);
  const origRename = fs.renameSync;
  let pqFailed = false;
  let curAlwaysPresent = true;
  const spy = spyOn(fs, "renameSync").mockImplementation((src, dst) => {
    if (!fs.existsSync(join(dir, STATION_KEY))) curAlwaysPresent = false;
    if (!pqFailed && String(src).endsWith(NEXT_PQ_KEY)) {
      pqFailed = true;
      throw new Error("simulated pq rename failure");
    }
    return origRename(src, dst);
  });
  try {
    expect(() => keygenActivate(dir)).toThrow("simulated pq rename failure");
  } finally {
    spy.mockRestore();
  }
  expect(curAlwaysPresent).toBe(true);
  expect(currentSigningKey(dir).id).toBe(first.id);
  expect(fs.existsSync(join(dir, NEXT_KEY))).toBe(true);
  expect(fs.existsSync(join(dir, NEXT_PQ_KEY))).toBe(true);
  expect(fs.existsSync(join(dir, `${STATION_KEY}.bak`))).toBe(false);
  expect(verify(L2, L3, sign(L2, L3, currentSigningKey(dir).path), first.pub, first.pqPub)).toBe(true);
  const active = keygenActivate(dir);
  expect(active.id).toBe(next.id);
  expect(currentSigningKey(dir).id).toBe(next.id);
});

test("keygenActivate surfaces rollback failure alongside the activation error", () => {
  keygen(dir);
  keygenRotate(dir);
  const origRename = fs.renameSync;
  const spy = spyOn(fs, "renameSync").mockImplementation((src, dst) => {
    if (String(src).endsWith(NEXT_PQ_KEY)) throw new Error("simulated pq rename failure");
    if (String(src).endsWith(`${STATION_KEY}.bak`)) throw new Error("simulated restore failure");
    return origRename(src, dst);
  });
  try {
    expect(() => keygenActivate(dir)).toThrow(/simulated pq rename failure.*rollback failed:.*simulated restore failure/);
  } finally {
    spy.mockRestore();
  }
});

test("keygen cleans up newly created files when write or close fails so O_EXCL does not block retry", () => {
  const writeSpy = spyOn(fs, "writeFileSync").mockImplementationOnce(() => {
    throw new Error("simulated write failure");
  });
  const origClose = fs.closeSync;
  const closeSpy = spyOn(fs, "closeSync").mockImplementationOnce((fd) => {
    origClose(fd);
    throw new Error("simulated close failure");
  });
  try {
    expect(() => keygen(dir)).toThrow("simulated write failure");
  } finally {
    writeSpy.mockRestore();
    closeSpy.mockRestore();
  }
  expect(fs.existsSync(join(dir, STATION_KEY))).toBe(false);
  expect(fs.existsSync(join(dir, STATION_PQ_KEY))).toBe(false);
  const origWrite = fs.writeFileSync;
  let calls = 0;
  const spy2 = spyOn(fs, "writeFileSync").mockImplementation((...args: Parameters<typeof fs.writeFileSync>) => {
    calls++;
    if (calls === 2) throw new Error("simulated pq write failure");
    return origWrite(...args);
  });
  try {
    expect(() => keygen(dir)).toThrow("simulated pq write failure");
  } finally {
    spy2.mockRestore();
  }
  expect(fs.existsSync(join(dir, STATION_KEY))).toBe(false);
  expect(fs.existsSync(join(dir, STATION_PQ_KEY))).toBe(false);
  const k = keygen(dir);
  expect(currentSigningKey(dir).id).toBe(k.id);
});
