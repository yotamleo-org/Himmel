// llm-slim-residue.mjs — count the test key, the run token and a control marker in a VM's files; needles come from env, only counts are printed.
import fs from "node:fs";
import path from "node:path";

const needles = {
  key: process.env.OPENROUTER_TEST_API_KEY || "",
  token: process.env.SLIM_SCAN_TOKEN || "",
  control: process.env.SLIM_SCAN_CONTROL || "",
};
const die = (code, msg) => { process.stderr.write("llm-slim-residue: " + msg + "\n"); process.exit(code); };
for (const [k, v] of Object.entries(needles)) if (v.length < 16) die(2, "no " + k + " needle");

const [diskDir, ...hostFiles] = process.argv.slice(2);
if (!diskDir) die(2, "usage: llm-slim-residue.mjs <vm-dir> [host-file...]");

const buffers = Object.fromEntries(Object.entries(needles).map(([k, v]) => [k, Buffer.from(v)]));
const overlap = Math.max(...Object.values(buffers).map((b) => b.length)) - 1;
const chunk = Buffer.alloc(8 * 1024 * 1024 + overlap);

function count(file) {
  const hits = { key: 0, token: 0, control: 0, bytes: 0 };
  const fd = fs.openSync(file, "r");
  let carry = 0;
  for (;;) {
    const read = fs.readSync(fd, chunk, carry, chunk.length - carry, null);
    if (read === 0) break;
    const view = chunk.subarray(0, carry + read);
    for (const [k, b] of Object.entries(buffers)) {
      for (let i = view.indexOf(b); i !== -1; i = view.indexOf(b, i + 1)) if (i + b.length > carry) hits[k] += 1;
    }
    hits.bytes += read;
    carry = Math.min(overlap, view.length);
    view.copy(chunk, 0, view.length - carry);
  }
  fs.closeSync(fd);
  return hits;
}

const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
  const p = path.join(dir, e.name);
  if (e.isDirectory()) return walk(p);
  return e.isFile() ? [p] : [];
});

const total = { files: 0, bytes: 0, key_hits: 0, token_hits: 0, control_hits: 0 };
for (const f of walk(diskDir)) {
  const h = count(f);
  total.files += 1;
  total.bytes += h.bytes;
  total.key_hits += h.key;
  total.token_hits += h.token;
  total.control_hits += h.control;
}
for (const f of hostFiles) {
  const h = count(f);
  total.key_hits += h.key;
  total.token_hits += h.token;
}
process.stdout.write(JSON.stringify(total) + "\n");
if (total.key_hits > 0 || total.token_hits > 0) process.exit(1);
if (total.control_hits === 0) die(4, "the control marker the guest wrote is not visible, so zero hits proves nothing");
