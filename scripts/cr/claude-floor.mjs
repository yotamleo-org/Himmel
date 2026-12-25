#!/usr/bin/env node
// claude-floor.mjs — the claude-floor review's snapshot + provenance stamp
// One file, so the signer (claude-floor-review.sh)
// and the verifier (clear-review-marker.sh floor_provenance_ok) share ONE
// definition of the signed payload.
//
//   snapshot <head> <dest>  materialise every tracked file at <head> from its
//                           RAW blob (no smudge/clean filter, no eol or
//                           working-tree-encoding conversion): the reviewer
//                           reads exactly the bytes the provenance hash covers.
//                           A symlink becomes an inert file holding its target.
//   sign <artifact.json> <registry-row.json>
//                           print the artifact with a `stamp` added: an ed25519
//                           signature over its provenance fields, made with the
//                           private key in the key dir. Refuses unless the
//                           registry row is a completed, is_error=false
//                           dispatch with the artifact's dispatch + session id.
//   verify <artifact.json>  exit 0 iff the stamp verifies against the PUBLIC key
//                           in the key dir; else exit 1 with the reason on stderr.
//   key-check               exit 0 iff a matching key pair is provisioned (the
//                           signer checks this BEFORE spending a review).
//   init-key                OPERATOR, once: create the key dir (0700) with
//                           signing.key (0600) + signing.pub. Idempotent; never
//                           overwrites. A missing key fails every other command
//                           CLOSED and names this command.
//
// Key dir: $CR_FLOOR_KEY_DIR, default ~/.himmel/cr-floor-key — outside every
// worktree, git dir and review snapshot. Tests point it at a temp dir.
//
// Trust boundary. The headless reviewer runs with tools Read/Grep/Glob/Write,
// cwd = the snapshot, no Bash, under --permission-mode acceptEdits. What keeps
// it out of the key dir is Claude Code's working-directory permission model: a
// read or write outside cwd needs a grant the non-interactive session is never
// given. That is NOT OS isolation (the process could open the file), and it is
// unproven here: no test runs a live headless review. The
// signer signs only after reading its own claude-headless.sh registry row
// (completed, is_error=false, a session id), and the payload binds that row's
// dispatch id and session id. The verifier needs only the public key, so the
// gate holds no secret: moving the private key to another uid later changes
// the signer alone.
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const die = (msg, rc = 1) => { process.stderr.write(`claude-floor: ${msg}\n`); process.exit(rc); };
const keyDir = () => process.env.CR_FLOOR_KEY_DIR || path.join(os.homedir(), ".himmel", "cr-floor-key");
const git = (args, opts = {}) => spawnSync("git", args, { maxBuffer: 1 << 30, ...opts });

function payload(a) {
    const findings = crypto.createHash("sha256").update(JSON.stringify(a.findings ?? null)).digest("hex");
    return Buffer.from(JSON.stringify(["cr-floor-stamp/v2", a.schema, a.head, a.base, a.diff_hash, a.session_id, a.dispatch_id, a.model ?? null, a.family ?? null, findings]));
}
function payload3(a, station) {
    const v = JSON.parse(payload(a));
    v[0] = "cr-floor-stamp/v3";
    return Buffer.from(JSON.stringify([...v, station]));
}
const require = createRequire(import.meta.url);
const stations = () => require("../lib/station-id.cjs");
const SCHEMA = 2;
const keyId = (pub) => crypto.createHash("sha256").update(pub.export({ type: "spki", format: "der" })).digest("hex").slice(0, 16);
const readArtifact = (f) => { try { return JSON.parse(fs.readFileSync(f, "utf8")); } catch (_) { return die(`cannot parse ${f}`); } };

export function snapshotPath(dest, name, p = path) {
    if (name.split("/").some((c) => c === "" || c === "." || c === ".." || c.includes("\\") || c.includes(":"))) return null;
    const file = p.resolve(dest, name), rel = p.relative(p.resolve(dest), file);
    return rel === "" || rel === ".." || rel.startsWith(".." + p.sep) || p.isAbsolute(rel) ? null : file;
}

const BATCH_BYTES = 64 << 20, RECORD_SLACK = 128;
const catBatch = (shas, maxBuffer) => git(["cat-file", "--batch"], { input: shas.join("\n") + "\n", maxBuffer });

export function eachBlob(blobs, fn, { limit = BATCH_BYTES, cat = catBatch } = {}) {
    for (let i = 0; i < blobs.length;) {
        let j = i, bytes = 0;
        do bytes += blobs[j++].size; while (j < blobs.length && bytes + blobs[j].size <= limit);
        const batch = blobs.slice(i, j);
        i = j;
        const res = cat(batch.map((e) => e.sha), bytes + batch.length * RECORD_SLACK + 1024);
        if (res.status !== 0) throw new Error(`git cat-file --batch failed: ${res.error?.message ?? res.stderr}`);
        const out = res.stdout;
        let pos = 0;
        for (const e of batch) {
            const nl = out.indexOf(0x0a, pos);
            if (nl < 0) throw new Error(`cat-file output truncated at ${e.sha}`);
            const fields = out.subarray(pos, nl).toString().split(" ");
            const [sha, type, size] = fields;
            if (fields.length !== 3 || !/^\d+$/.test(size) || sha !== e.sha || type !== "blob") throw new Error(`unexpected cat-file record for ${e.sha}: ${sha} ${type}`);
            if (Number(size) !== e.size) throw new Error(`cat-file size ${size} != listed ${e.size} at ${e.sha}`);
            const bodyStart = nl + 1, bodyEnd = bodyStart + e.size;
            if (bodyEnd >= out.length || out[bodyEnd] !== 0x0a) throw new Error(`cat-file output truncated at ${e.sha}`);
            fn(e, out.subarray(bodyStart, bodyEnd));
            pos = bodyEnd + 1;
        }
        if (pos !== out.length) throw new Error("unexpected trailing cat-file output");
    }
}

function snapshot(head, dest) {
    const ls = git(["ls-tree", "-r", "-l", "-z", "--full-tree", head]);
    if (ls.status !== 0) die(`git ls-tree ${head} failed: ${ls.stderr}`);
    const listing = ls.stdout.toString("utf8");
    if (!Buffer.from(listing, "utf8").equals(ls.stdout)) die(`${head} has a path that is not valid UTF-8; the snapshot cannot reproduce it`);
    const entries = [];
    for (const rec of listing.split("\0")) {
        if (!rec) continue;
        const tab = rec.indexOf("\t");
        const m = /^(\d+) (\w+) ([0-9a-f]+) +(\d+|-)$/.exec(rec.slice(0, tab));
        if (!m) die(`unexpected ls-tree record in ${head}: ${JSON.stringify(rec.slice(0, tab))}`);
        const name = rec.slice(tab + 1);
        const file = snapshotPath(dest, name);
        if (file === null) die(`${head} has a path that could leave the snapshot: ${JSON.stringify(name)}`);
        entries.push({ mode: m[1], type: m[2], sha: m[3], size: m[4] === "-" ? 0 : Number(m[4]), file });
    }
    const blobs = entries.filter((e) => e.type === "blob");
    try {
        eachBlob(blobs, (e, body) => {
            try {
                fs.mkdirSync(path.dirname(e.file), { recursive: true });
                fs.writeFileSync(e.file, body, { mode: e.mode === "100755" ? 0o755 : 0o644, flag: "wx" });
            } catch (err) {
                die(`${e.file} collides with another path in ${head} on this filesystem (${err.code}); the snapshot cannot reproduce the tree`);
            }
        });
    } catch (err) { die(err.message); }
    for (const e of entries) if (e.type === "commit") {
        try { fs.mkdirSync(e.file, { recursive: true }); } catch (err) { die(`${e.file} collides with another path in ${head} on this filesystem (${err.code})`); }
    }
}

function initKey() {
    const dir = keyDir(), privF = path.join(dir, "signing.key"), pubF = path.join(dir, "signing.pub");
    if (fs.existsSync(privF) || fs.existsSync(pubF)) {
        if (!(fs.existsSync(privF) && fs.existsSync(pubF))) die(`${dir} holds only half a key pair; inspect it by hand (nothing overwritten)`);
        keyPrivate(privF);
        process.stdout.write(`claude-floor: key pair already present in ${dir} (unchanged)\n`);
        return;
    }
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(dir, 0o700);
    const { privateKey, publicKey } = crypto.generateKeyPairSync("ed25519");
    fs.writeFileSync(privF, privateKey.export({ type: "pkcs8", format: "pem" }), { mode: 0o600, flag: "wx" });
    fs.writeFileSync(pubF, publicKey.export({ type: "spki", format: "pem" }), { mode: 0o644, flag: "wx" });
    process.stdout.write(`claude-floor: created the floor signing key pair in ${dir} (key ${keyId(publicKey)})\n`);
}

function keyPrivate(f) {
    if ((fs.statSync(f).mode & 0o077) !== 0) die(`${f} is readable by other users; restrict it: chmod 600 ${f}`);
}

function loadKey(name) {
    const f = path.join(keyDir(), name);
    if (name === "signing.key" && fs.existsSync(f)) keyPrivate(f);
    try {
        const pem = fs.readFileSync(f);
        return name === "signing.key" ? crypto.createPrivateKey(pem) : crypto.createPublicKey(pem);
    } catch (_) {
        return die(`no floor signing key at ${f}. The operator provisions it once: node scripts/cr/claude-floor.mjs init-key`);
    }
}

function keyCheck() {
    const priv = loadKey("signing.key");
    if (keyId(crypto.createPublicKey(priv)) !== keyId(loadKey("signing.pub"))) die(`signing.key and signing.pub in ${keyDir()} are not one key pair`);
}

function sign(file, rowFile) {
    const a = readArtifact(file), r = readArtifact(rowFile);
    if (a.schema !== SCHEMA) die(`artifact schema ${a.schema} is not ${SCHEMA}`);
    if (r.status !== "completed" || r.outcome?.is_error !== false) die(`registry row ${rowFile} is not a completed, is_error=false dispatch`);
    if (typeof r.id !== "string" || r.id === "" || r.id !== a.dispatch_id) die(`registry row id ${r.id} is not the artifact's dispatch id ${a.dispatch_id}`);
    if (typeof r.outcome.session_id !== "string" || r.outcome.session_id === "" || r.outcome.session_id !== a.session_id) die(`registry row session id is not the artifact's session id`);
    const priv = loadKey("signing.key");
    const station = stations().stationId();
    a.stamp = { alg: "ed25519", key_id: keyId(crypto.createPublicKey(priv)), sig: crypto.sign(null, payload3(a, station), priv).toString("base64"), station_id: station };
    process.stdout.write(JSON.stringify(a) + "\n");
}

const trustFile = (id) => path.join(keyDir(), "trusted", `${id}.pub`);
function trustedKey(id) {
    if (id === stations().stationId()) return { pub: loadKey("signing.pub"), local: true };
    let pem;
    try { pem = fs.readFileSync(trustFile(id)); } catch (_) { return { error: `no trust file ${trustFile(id)} for station ${id}` }; }
    try { return { pub: crypto.createPublicKey(pem), local: false }; } catch (_) { return { error: `trust file ${trustFile(id)} is not a public key` }; }
}

function checkArtifact(a) {
    const s = a?.stamp;
    if (!s || s.alg !== "ed25519" || typeof s.sig !== "string") return { error: "floor artifact carries no ed25519 stamp (hand-written, or from before stamping existed)" };
    if (a.schema !== SCHEMA) return { error: `floor artifact schema ${a.schema} is not ${SCHEMA}` };
    if (typeof a.dispatch_id !== "string" || a.dispatch_id.trim() === "") return { error: "floor artifact carries no dispatch id" };
    const v3 = "station_id" in s;
    let pub, local = true;
    if (v3) {
        if (!stations().isStationId(s.station_id)) return { error: `floor stamp names an invalid station ${JSON.stringify(s.station_id)}` };
        const t = trustedKey(s.station_id);
        if (t.error) return t;
        ({ pub, local } = t);
    } else pub = loadKey("signing.pub");
    const k = keyId(pub);
    if (s.key_id !== k) return { error: local ? `floor stamp key ${s.key_id} is not this machine's floor signing key ${k}` : `floor stamp key ${s.key_id} is not the trusted key ${k} for station ${s.station_id}` };
    if (!crypto.verify(null, v3 ? payload3(a, s.station_id) : payload(a), pub, Buffer.from(s.sig, "base64"))) return { error: "floor stamp signature does not verify (the artifact was edited after signing, or signed by another key)" };
    return { line: v3 ? `claude-floor: stamp verified: station ${s.station_id} (${local ? "local" : "trusted"}), key ${k}` : `claude-floor: stamp verified: legacy stamp, local key ${k}` };
}

function verify(file) {
    const r = checkArtifact(readArtifact(file));
    if (r.error) die(r.error);
    process.stdout.write(r.line + "\n");
}

const sha256 = (s) => crypto.createHash("sha256").update(s).digest("hex");
const artifactBytes = (art) => JSON.stringify(art) + "\n";
const bundlePayload = (b) => Buffer.from(JSON.stringify(["himmel-station-bundle/v1", b.station_id, b.head, b.branch,
    sha256(b.rows.join("\n")), b.artifact === null ? null : sha256(artifactBytes(b.artifact))]));
const EXCLUDED = new Set([
    "judge-go", "evidence",
    "lineage",
]);
const parseRow = (l) => { try { const o = JSON.parse(l); return o && typeof o === "object" && !Array.isArray(o) ? o : null; } catch (_) { return null; } };

export function inScope(lines, head, branch) {
    const rows = lines.map(parseRow);
    const hit = (h) => typeof h === "string" && (h === head || (h.length >= 7 && head.startsWith(h)));
    const picked = new Set();
    rows.forEach((o, i) => {
        if (o && (hit(o.head) || o.target_head === head || (branch !== "" && o.branch === branch))) picked.add(i);
    });
    const key = (branchName, h, id, art, persp) => JSON.stringify([branchName, h, id, art || "diff", persp || "off"]);
    const amends = new Map();
    rows.forEach((o, i) => {
        if (!o || o.kind !== "amend" || !o.set || typeof o.set !== "object") return;
        const k = key(o.branch || "", o.target_head, o.finding_id, o.artifact, o.perspective);
        if (!amends.has(k)) amends.set(k, []);
        amends.get(k).push(i);
    });
    rows.forEach((o, i) => {
        if (!o || o.kind !== "finding") return;
        const match = [...new Set(["", o.branch || ""])].flatMap((b) => amends.get(key(b, o.head, o.finding_id, o.artifact, o.perspective)) || []);
        if (hit(o.head) || match.some((j) => hit(rows[j].set.head))) [i, ...match].forEach((j) => picked.add(j));
    });
    const pair = (o) => JSON.stringify([o.head, o.model]);
    const pairs = new Set([...picked].filter((i) => rows[i].kind === "avail").map((i) => pair(rows[i])));
    rows.forEach((o, i) => { if (o && o.kind === "avail" && pairs.has(pair(o))) picked.add(i); });
    return picked;
}

const readLines = (f) => fs.readFileSync(f, "utf8").split("\n").filter(Boolean);

function bundleExport(head, branch, ledger, out) {
    const { resolve } = stations();
    const me = resolve();
    let lines;
    try { lines = readLines(ledger); } catch (_) { die(`cannot read the ledger ${ledger}`); }
    const scope = inScope(lines, head, branch);
    const rows = [];
    lines.forEach((l, i) => {
        if (!scope.has(i)) return;
        const o = parseRow(l);
        if (EXCLUDED.has(o.kind)) return;
        if (o.station_id !== me.id) die(`export refused: an in-scope ${o.kind} row is ${o.station_id === undefined ? "unstamped (legacy)" : `stamped ${JSON.stringify(o.station_id)}`}, not ${me.id}`);
        rows.push(l);
    });
    const art = path.join(path.dirname(path.resolve(ledger)), "cr-floor", `${head}.json`);
    const artifact = fs.existsSync(art) ? readArtifact(art) : null;
    const b = { v: 1, station_id: me.id, head, branch, rows, artifact };
    const priv = loadKey("signing.key");
    b.stamp = { alg: "ed25519", key_id: keyId(crypto.createPublicKey(priv)), sig: crypto.sign(null, bundlePayload(b), priv).toString("base64") };
    fs.writeFileSync(out, JSON.stringify(b) + "\n");
    process.stderr.write(`claude-floor: exported ${rows.length} rows by station ${me.id} (${me.source}); the importer needs trusted/${me.id}.pub\n`);
}

export function checkBundle(bytes) {
    const { isStationId, stationId } = stations();
    let b;
    try { b = JSON.parse(bytes); } catch (_) { return { error: "bundle does not parse as JSON" }; }
    if (!b || typeof b !== "object" || b.v !== 1 || !Array.isArray(b.rows) || !b.rows.every((r) => typeof r === "string" && !r.includes("\n")) ||
        typeof b.head !== "string" || !/^[0-9a-f]{40}$/.test(b.head) || typeof b.branch !== "string" || !("artifact" in b) ||
        (b.artifact !== null && typeof b.artifact !== "object")) return { error: "bundle does not parse as JSON of the v1 shape" };
    if (!isStationId(b.station_id)) return { error: "bundle station is invalid" };
    if (b.station_id === stationId()) return { error: `bundle station ${b.station_id} is this station` };
    const t = trustedKey(b.station_id);
    if (t.error) return t;
    const k = keyId(t.pub), s = b.stamp;
    if (!s || s.key_id !== k) return { error: `bundle key_id ${s?.key_id} does not match the trusted key ${k} of ${b.station_id}` };
    if (s.alg !== "ed25519" || typeof s.sig !== "string" || !crypto.verify(null, bundlePayload(b), t.pub, Buffer.from(s.sig, "base64"))) return { error: "bundle signature does not verify" };
    const rows = b.rows.map(parseRow);
    let n = rows.indexOf(null);
    if (n >= 0) return { error: `bundle row ${n + 1} does not parse` };
    n = rows.findIndex((o) => o.station_id !== b.station_id);
    if (n >= 0) return { error: `bundle row ${n + 1} carries another station_id` };
    const scope = inScope(b.rows, b.head, b.branch);
    n = rows.findIndex((o, i) => !scope.has(i) || EXCLUDED.has(o.kind));
    if (n >= 0) return { error: `bundle row ${n + 1} is out of scope or of an excluded kind` };
    if (b.artifact !== null) {
        if (b.artifact.head !== b.head) return { error: "bundle artifact head is not the bundle head" };
        if (!b.artifact.stamp || b.artifact.stamp.station_id !== b.station_id) return { error: "bundle artifact stamp is missing or from another station" };
        const r = checkArtifact(b.artifact);
        if (r.error) return r;
    }
    return { bundle: b, keyId: k };
}

function bundleVerify(file) {
    let bytes;
    try { bytes = fs.readFileSync(file, "utf8"); } catch (_) { die(`cannot read ${file}`); }
    const r = checkBundle(bytes);
    if (r.error) die(r.error);
    const b = r.bundle;
    process.stdout.write(`bundle verified: station ${b.station_id}, key ${r.keyId}, head ${b.head.slice(0, 8)}, ${b.rows.length} rows, artifact ${b.artifact ? "yes" : "no"}\n`);
}

function bundleRowsCheck(ledger, dir, head, branch) {
    const unreadable = (what) => die(`cannot read ${what}`, 2);
    let lines, names = [];
    try { lines = readLines(ledger); } catch (_) { unreadable(ledger); }
    const store = path.join(dir, "cr-station");
    try { names = fs.readdirSync(store).filter((n) => n.endsWith(".json") && !n.startsWith(".")).sort(); } catch (err) { if (err.code !== "ENOENT") unreadable(store); }
    const { isStationId, stationId } = stations();
    let local;
    const foreign = new Map(), judge = new Set();
    let invalid = 0;
    for (const i of inScope(lines, head, branch)) {
        const o = parseRow(lines[i]);
        if (!("station_id" in o)) continue;
        if (!isStationId(o.station_id)) { invalid++; continue; }
        local ??= stationId();
        if (o.station_id === local) continue;
        if (!foreign.has(o.station_id)) foreign.set(o.station_id, []);
        foreign.get(o.station_id).push(lines[i]);
        if (EXCLUDED.has(o.kind)) judge.add(o.station_id);
    }
    const bundles = names.map((n) => {
        const f = path.join(store, n);
        let bytes;
        try { bytes = fs.readFileSync(f, "utf8"); } catch (_) { return unreadable(f); }
        let station = null;
        try { station = JSON.parse(bytes).station_id; } catch (_) { station = null; }
        return { station, bytes };
    });
    const ok = [], bad = [];
    for (const [station, rows] of [...foreign].sort()) {
        const mine = bundles.filter((b) => b.station === station);
        const checked = mine.map((b) => checkBundle(b.bytes));
        const good = checked.filter((r) => !r.error);
        const covered = new Set(good.flatMap((r) => r.bundle.rows));
        const missing = rows.filter((l) => !covered.has(l)).length;
        if (!missing) { ok.push(`covered: ${station} ${rows.length} rows, key ${good[0].keyId}`); continue; }
        let cause;
        if (!fs.existsSync(trustFile(station))) cause = `no trust file; the operator adds ~/.himmel/cr-floor-key/trusted/${station}.pub`;
        else if (judge.has(station)) cause = "not in any verified bundle (edited or hand-appended)";
        else if (!mine.length) cause = "no stored bundle; run node scripts/cr/claude-floor.mjs bundle-import <file>";
        else if (!good.length) cause = `stored bundle refused: ${checked[0].error}`;
        else cause = "not in any verified bundle (edited or hand-appended)";
        bad.push(`${station}: ${missing} row(s), ${cause}`);
    }
    if (invalid) bad.push(`${invalid} row(s) with an invalid station_id`);
    if (bad.length) { process.stdout.write(bad.join("\n") + "\n"); process.exit(1); }
    process.stdout.write((ok.length ? ok.join("\n") : "covered: no foreign-station rows") + "\n");
}

const fault = () => (process.env.HIMMEL_TEST_FIXTURE === "1" ? process.env.CR_IMPORT_FAULT || "" : "");
class Stop { constructor(rc, msg) { this.rc = rc; this.msg = msg; } }
const injected = (name) => { if (fault() === name) throw new Error(`injected ${name} fault`); };
const fileBytes = (f) => { try { return fs.readFileSync(f); } catch (err) { if (err.code === "ENOENT") return null; throw err; } };

function installNoReplace(dest, data) {
    const tmp = `${dest}.tmp.${process.pid}`;
    fs.writeFileSync(tmp, data);
    try { fs.linkSync(tmp, dest); return "written"; } catch (err) {
        if (err.code !== "EEXIST") throw err;
        return fs.readFileSync(dest, "utf8") === data ? "present" : "differs";
    } finally { fs.rmSync(tmp, { force: true }); }
}

function writeJournal(file, value, point) {
    const tmp = `${file}.tmp.${process.pid}`;
    try {
        injected(point);
        fs.writeFileSync(tmp, JSON.stringify(value) + "\n");
        fs.renameSync(tmp, file);
    } finally { fs.rmSync(tmp, { force: true }); }
}

function appendOnce(ledger, data) {
    const m = /^append:(\d+)$/.exec(fault());
    let fd;
    try {
        fd = fs.openSync(ledger, "a");
        return fs.writeSync(fd, data, 0, m ? Math.min(Number(m[1]), data.length) : data.length);
    } catch (_) { return 0; } finally { if (fd !== undefined) fs.closeSync(fd); }
}

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch (err) { return err.code === "EPERM"; } };

function stationImport(file, ledger) {
    const D = path.dirname(path.resolve(ledger));
    const lock = path.join(D, "cr-station.import.lock"), store = path.join(D, "cr-station"), journal = path.join(store, ".pending.json");
    let owned = false;
    try {
        if (!fs.existsSync(D) || !fs.statSync(D).isDirectory()) throw new Stop(2, `destination directory ${D} does not exist`);
        let bytes;
        try { bytes = fs.readFileSync(file, "utf8"); } catch (_) { throw new Stop(2, `cannot read ${file}`); }
        const checked = checkBundle(bytes);
        if (checked.error) throw new Stop(2, checked.error);
        const b = checked.bundle, digest = sha256(bytes), H8 = b.head.slice(0, 8);
        try { fs.mkdirSync(lock); owned = true; } catch (err) { throw new Stop(2, err.code === "EEXIST" ? `import lock held at ${lock}; if no bundle-import is running, remove it with: rmdir ${lock}` : `cannot lock ${lock}: ${err.code}`); }
        let readers = [];
        try { readers = fs.readdirSync(path.join(D, "cr-station.readers")); } catch (err) { if (err.code !== "ENOENT") throw new Stop(2, `cannot read the item-4 reader markers: ${err.code}`); }
        if (readers.some((n) => /^\d+$/.test(n) && alive(Number(n)))) throw new Stop(2, "item-4 evaluation in progress; retry");
        const art = b.artifact === null ? null : artifactBytes(b.artifact);
        const artFile = path.join(D, "cr-floor", `${b.head}.json`);
        const state = () => {
            const have = (fileBytes(ledger) || Buffer.alloc(0));
            const lines = have.toString("utf8").split("\n");
            const at = new Map();
            lines.forEach((l, i) => { if (!at.has(l)) at.set(l, i); });
            const rows = [...new Set(b.rows)];
            return { have, rows, present: rows.filter((r) => at.has(r)).sort((x, y) => at.get(x) - at.get(y)), missing: rows.filter((r) => !at.has(r)) };
        };
        const interrupted = (offset, wrote, len) => new Stop(6, `import interrupted at offset ${offset} after ${wrote} of ${len} bytes; rerun bundle-import ${file}`);
        const finish = (offset, block, rest) => {
            const wrote = rest.length ? appendOnce(ledger, rest) : 0;
            if (wrote !== rest.length) throw interrupted(offset, block.length - rest.length + wrote, block.length);
            try { fs.rmSync(journal); } catch (_) { throw interrupted(offset, block.length, block.length); }
        };
        const publish = (artifact) => {
            let did = "none";
            if (artifact !== null) {
                injected("artifact");
                fs.mkdirSync(path.dirname(artFile), { recursive: true });
                if (fault() === "post-preflight-artifact") fs.writeFileSync(artFile, "{}\n", { flag: "wx" });
                did = installNoReplace(artFile, artifact);
                if (did === "differs") return did;
            }
            injected("bundle");
            installNoReplace(path.join(store, `${digest}.json`), bytes);
            return did;
        };
        const append = (rows) => {
            const have = fileBytes(ledger) || Buffer.alloc(0);
            const lead = have.length && have[have.length - 1] !== 10 ? "\n" : "";
            const block = Buffer.from(rows.length ? lead + rows.join("\n") + "\n" : "", "utf8");
            writeJournal(journal, { digest, phase: "append", offset: have.length, block: block.toString("utf8") }, "journal-append");
            return { offset: have.length, block };
        };
        const step5 = (fn) => { try { return fn(); } catch (err) { if (err instanceof Stop) throw err; throw new Stop(5, `publication failed: ${err.message}; rerun bundle-import ${file}`); } };

        const pendingRaw = fileBytes(journal);
        if (pendingRaw !== null) {
            let p;
            try { p = JSON.parse(pendingRaw); } catch (_) { throw new Stop(7, `ledger recovery required: ${journal} does not parse`); }
            if (p.digest !== digest) throw new Stop(2, `import of bundle ${String(p.digest).slice(0, 8)} is pending; rerun bundle-import with that bundle first`);
            if (p.phase === "publish") {
                if (step5(() => publish(art)) === "differs") throw new Stop(7, `a different floor artifact is now at ${artFile}`);
                const { offset, block } = step5(() => append(state().missing));
                finish(offset, block, block);
                process.stdout.write(`recovered ${b.station_id} bundle for ${H8}: ${block.length} of ${block.length} bytes completed\n`);
                return;
            }
            const block = Buffer.from(p.block, "utf8");
            const have = fileBytes(ledger) || Buffer.alloc(0);
            const tail = have.subarray(p.offset);
            if (have.length < p.offset || tail.length > block.length || !block.subarray(0, tail.length).equals(tail)) {
                throw new Stop(7, `ledger recovery required: bytes after offset ${p.offset} are not the interrupted import's`);
            }
            const rest = block.subarray(tail.length);
            finish(p.offset, block, rest);
            process.stdout.write(`recovered ${b.station_id} bundle for ${H8}: ${rest.length} of ${block.length} bytes completed\n`);
            return;
        }

        const { rows, present, missing } = state();
        if (art !== null) {
            const cur = fileBytes(artFile);
            if (cur !== null && cur.toString("utf8") !== art) throw new Stop(2, `a different floor artifact is already present at ${artFile}`);
        }
        const bad = [...present, ...missing].findIndex((l, i) => l !== rows[i]);
        if (bad >= 0) throw new Stop(2, `import would reorder rows already imported from ${b.station_id} (bundle row ${bad + 1}); re-establish this head's evidence on this station`);
        step5(() => { fs.mkdirSync(store, { recursive: true }); writeJournal(journal, { digest, phase: "publish" }, "journal"); });
        const did = step5(() => publish(art));
        if (did === "differs") {
            fs.rmSync(journal, { force: true });
            throw new Stop(2, `a different floor artifact appeared at ${artFile}`);
        }
        const { offset, block } = step5(() => append(missing));
        finish(offset, block, block);
        const floor = did === "written" ? "written" : did === "present" ? "already present" : "none";
        process.stdout.write(`imported ${b.station_id} bundle for ${H8}: ${b.rows.length} rows (${present.length} already present), floor artifact ${floor}\n`);
    } catch (err) {
        if (!(err instanceof Stop)) throw err;
        process.exitCode = err.rc;
        process.stderr.write(`station-import: ${err.msg}\n`);
    } finally {
        if (owned) fs.rmdirSync(lock);
    }
}

function bundleImport(file) {
    const writer = path.join(path.dirname(fileURLToPath(import.meta.url)), "ledger-append.sh");
    const p = spawnSync("bash", [writer, "station-import", "--bundle", file], { stdio: "inherit" });
    process.exit(p.status === null ? 1 : p.status);
}

const isCli = (() => { try { return import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href; } catch (_) { return false; } })();
const [cmd, ...args] = process.argv.slice(2);
if (!isCli) {}
else if (cmd === "snapshot" && args.length === 2) snapshot(args[0], args[1]);
else if (cmd === "sign" && args.length === 2) sign(args[0], args[1]);
else if (cmd === "verify" && args.length === 1) verify(args[0]);
else if (cmd === "key-check" && args.length === 0) keyCheck();
else if (cmd === "init-key" && args.length === 0) initKey();
else if (cmd === "bundle-export" && args.length === 4) bundleExport(...args);
else if (cmd === "bundle-verify" && args.length === 1) bundleVerify(args[0]);
else if (cmd === "bundle-import" && args.length === 1) bundleImport(args[0]);
else if (cmd === "bundle-rows-check" && args.length === 4) bundleRowsCheck(...args);
else if (cmd === "station-import" && args.length === 2) stationImport(args[0], args[1]);
else die("usage: claude-floor.mjs snapshot <head> <dest> | sign <artifact.json> <registry-row.json> | verify <artifact.json> | key-check | init-key | bundle-export <head> <branch> <ledger> <out> | bundle-verify <file> | bundle-import <file> | bundle-rows-check <ledger> <dir> <head> <branch>", 2);
