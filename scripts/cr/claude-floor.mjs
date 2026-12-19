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
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const die = (msg, rc = 1) => { process.stderr.write(`claude-floor: ${msg}\n`); process.exit(rc); };
const keyDir = () => process.env.CR_FLOOR_KEY_DIR || path.join(os.homedir(), ".himmel", "cr-floor-key");
const git = (args, opts = {}) => spawnSync("git", args, { maxBuffer: 1 << 30, ...opts });

function payload(a) {
    const findings = crypto.createHash("sha256").update(JSON.stringify(a.findings ?? null)).digest("hex");
    return Buffer.from(JSON.stringify(["cr-floor-stamp/v2", a.schema, a.head, a.base, a.diff_hash, a.session_id, a.dispatch_id, a.model ?? null, a.family ?? null, findings]));
}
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
    a.stamp = { alg: "ed25519", key_id: keyId(crypto.createPublicKey(priv)), sig: crypto.sign(null, payload(a), priv).toString("base64") };
    process.stdout.write(JSON.stringify(a) + "\n");
}

function verify(file) {
    const a = readArtifact(file);
    const s = a.stamp;
    if (!s || s.alg !== "ed25519" || typeof s.sig !== "string") die("floor artifact carries no ed25519 stamp (hand-written, or from before stamping existed)");
    if (a.schema !== SCHEMA) die(`floor artifact schema ${a.schema} is not ${SCHEMA}`);
    if (typeof a.dispatch_id !== "string" || a.dispatch_id.trim() === "") die("floor artifact carries no dispatch id");
    const pub = loadKey("signing.pub");
    if (s.key_id !== keyId(pub)) die(`floor stamp key ${s.key_id} is not this machine's floor signing key ${keyId(pub)}`);
    if (!crypto.verify(null, payload(a), pub, Buffer.from(s.sig, "base64"))) die("floor stamp signature does not verify (the artifact was edited after signing, or signed by another key)");
}

const isCli = (() => { try { return import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href; } catch (_) { return false; } })();
const [cmd, ...args] = process.argv.slice(2);
if (!isCli) {}
else if (cmd === "snapshot" && args.length === 2) snapshot(args[0], args[1]);
else if (cmd === "sign" && args.length === 2) sign(args[0], args[1]);
else if (cmd === "verify" && args.length === 1) verify(args[0]);
else if (cmd === "key-check" && args.length === 0) keyCheck();
else if (cmd === "init-key" && args.length === 0) initKey();
else die("usage: claude-floor.mjs snapshot <head> <dest> | sign <artifact.json> <registry-row.json> | verify <artifact.json> | key-check | init-key", 2);
