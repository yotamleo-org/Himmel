#!/usr/bin/env node
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const MANIFEST = "scripts/agents-md/skills-manifest.json";
const TEMPLATE = "scripts/agents-md/skill-stub.md";
const SKILLS_JSON = ".agents/skills.json";
const COMPAT = "docs/internals/harness-compat.md";
const DESIGN_TEST = "scripts/t3/test-antigravity-design-manifest.sh";
const SKILLS_DIR = ".agents/skills";
const START = "<!-- agents-skills:start -->";
const END = "<!-- agents-skills:end -->";
const POLICY = "policy:\n  allow_implicit_invocation: false\n";
const USAGE = "usage: skills.mjs --write | --check [--index] [--root <dir>]; exit 0 fresh or written, 1 stale, 2 cannot evaluate";
const DESC_MAX = 120;
const NAME_RE =/^[a-z0-9]+(-[a-z0-9]+)*$/;
const SOURCE_ROOTS = [
  /^\.claude\/commands\/[^/]+\.md$/,
  /^\.claude\/skills\/[^/]+\/SKILL\.md$/,
  /^marketplace\/plugins\/[^/]+\/skills\/[^/]+\/SKILL\.md$/,
  /^plugins\/[^/]+\/skills\/[^/]+\/SKILL\.md$/,
];
const SHARES = ["generated", "authored", "claude-only"];
const REASONS = ["claude-tool", "claude-session", "chief-role"];
const PLUGIN_NOTE =
  "Plugin skills this table does not list reach Codex only through a plugin named in `scripts/codex/himmel-plugin-set.conf` and installed by `scripts/codex/install-himmel-codex.sh`, and reach Antigravity only through a T3 profile whose entry in `scripts/t3/antigravity-profiles.json` resolves the plugin.";

class Cannot extends Error {}

const cannot = (msg) => {
  throw new Cannot(msg);
};

const sha256 = (buf) => createHash("sha256").update(buf).digest("hex");

function diskSource(root) {
  return {
    read(p) {
      try {
        return readFileSync(join(root, p));
      } catch {
        return null;
      }
    },
    files(prefix) {
      const out = [];
      const walk = (rel) => {
        let entries;
        try {
          entries = readdirSync(join(root, rel), { withFileTypes: true });
        } catch {
          return;
        }
        for (const e of entries) {
          const p = `${rel}/${e.name}`;
          if (e.isDirectory()) walk(p);
          else out.push(p);
        }
      };
      walk(prefix);
      return out.sort();
    },
    dirs(prefix) {
      try {
        return readdirSync(join(root, prefix), { withFileTypes: true })
          .filter((e) => e.isDirectory())
          .map((e) => e.name)
          .sort();
      } catch {
        return [];
      }
    },
  };
}

function git(root, args, input) {
  const r = spawnSync("git", ["-C", root, ...args], { input, maxBuffer: 1 << 28 });
  if (r.error || r.status !== 0) cannot(`git ${args[0]} failed in ${root}: ${(r.stderr || "").toString().trim() || r.error}`);
  return r.stdout;
}

function indexSource(root) {
  const entries = git(root, ["ls-files", "-s", "-z"])
    .toString("utf8")
    .split("\0")
    .filter(Boolean)
    .map((line) => {
      const m = /^(\d+) ([0-9a-f]+) (\d)\t(.*)$/s.exec(line);
      if (!m) cannot(`unreadable git ls-files entry: ${line}`);
      if (m[3] !== "0") cannot(`${m[4]}: unmerged index entry; resolve it first`);
      return { path: m[4], sha: m[2] };
    });
  const wanted = (p) =>
    p.startsWith(".agents/") ||
    p === MANIFEST ||
    p === TEMPLATE ||
    p === COMPAT ||
    p === DESIGN_TEST ||
    SOURCE_ROOTS.some((re) => re.test(p));
  const need = entries.filter((e) => wanted(e.path));
  const blobs = new Map();
  if (need.length) {
    const out = git(root, ["cat-file", "--batch"], need.map((e) => e.sha).join("\n") + "\n");
    let pos = 0;
    for (const e of need) {
      const nl = out.indexOf(0x0a, pos);
      const header = out.subarray(pos, nl).toString("utf8").split(" ");
      if (header[1] !== "blob") cannot(`${e.path}: not a blob in the index`);
      const size = Number(header[2]);
      blobs.set(e.path, out.subarray(nl + 1, nl + 1 + size));
      pos = nl + 1 + size + 1;
    }
  }
  const paths = entries.map((e) => e.path).sort();
  return {
    read: (p) => blobs.get(p) ?? null,
    files: (prefix) => paths.filter((p) => p.startsWith(`${prefix}/`)),
    dirs: (prefix) => {
      const set = new Set();
      for (const p of paths) if (p.startsWith(`${prefix}/`)) set.add(p.slice(prefix.length + 1).split("/")[0]);
      return [...set].sort();
    },
  };
}

function frontMatter(buf) {
  const lines = buf.toString("utf8").split("\n");
  if (lines[0] !== "---") return null;
  const end = lines.indexOf("---", 1);
  return end < 0 ? null : lines.slice(1, end);
}

function isManual(fm, path) {
  if (!fm) return false;
  const lines = fm.filter((l) => l.startsWith("disable-model-invocation:"));
  if (lines.length === 0) return false;
  if (lines.length > 1) return cannot(`${path}: disable-model-invocation is declared ${lines.length} times`);
  const value = lines[0].slice("disable-model-invocation:".length).trim();
  if (/^(?:true|"true"|'true')$/.test(value)) return true;
  if (/^(?:false|"false"|'false')$/.test(value)) return false;
  return cannot(`${path}: disable-model-invocation must be exactly true or false, found ${JSON.stringify(value)}`);
}

function parseSource(src, path, what) {
  const buf = src.read(path);
  if (buf === null) cannot(`${path}: ${what} source is missing`);
  const fm = frontMatter(buf);
  if (!fm) cannot(`${path}: no front matter`);
  const di = fm.findIndex((l) => l.startsWith("description:"));
  if (di < 0) cannot(`${path}: no description line`);
  const value = fm[di].slice("description:".length).trim();
  const next = fm[di + 1];
  if (!value || /^[>|]/.test(value) || (next !== undefined && /^[ \t]/.test(next))) {
    cannot(`${path}: the description must be one line`);
  }
  const nameLine = fm.find((l) => l.startsWith("name:"));
  return {
    buf,
    descLine: fm[di],
    descValue: value,
    name: nameLine ? nameLine.slice(5).trim().replace(/^["']|["']$/g, "") : null,
    manual: isManual(fm, path),
  };
}

function validateClaudeOnlyRow(r, tag) {
  if (!REASONS.includes(r.reason)) cannot(`${MANIFEST}: ${tag}: claude-only needs a reason of ${REASONS.join(", ")}`);
  if (typeof r.why !== "string" || !r.why.trim()) cannot(`${MANIFEST}: ${tag}: claude-only needs a why`);
}

function validateSharedRow(r, tag, claim) {
  if (typeof r.antigravity !== "boolean") cannot(`${MANIFEST}: ${tag}: antigravity must be true or false`);
  if (r.antigravity === false && (typeof r.why !== "string" || !r.why.trim())) cannot(`${MANIFEST}: ${tag}: antigravity false needs a why`);
  if (r.description !== undefined && r.share !== "generated") cannot(`${MANIFEST}: ${tag}: only a generated row may set description`);
  if (r.share === "generated") {
    if (!SOURCE_ROOTS.some((re) => re.test(r.source))) cannot(`${MANIFEST}: ${tag}: a generated source must sit under one of the four source roots`);
    if (r.description !== undefined && (typeof r.description !== "string" || !r.description.trim() || /[\r\n]/.test(r.description))) {
      cannot(`${MANIFEST}: ${tag}: description must be one non-empty line`);
    }
    return;
  }
  if (r.source !== `${SKILLS_DIR}/${r.name}/SKILL.md`) cannot(`${MANIFEST}: ${tag}: an authored source must be ${SKILLS_DIR}/${r.name}/SKILL.md`);
  if (r.covers === undefined) {
    if (r.standalone !== true) cannot(`${MANIFEST}: ${tag}: an authored row needs covers, or standalone: true`);
  } else {
    if (!/^\.claude\/commands\/[^/]+\.md$/.test(r.covers)) cannot(`${MANIFEST}: ${tag}: covers must name a .claude/commands file`);
    claim(r.covers, r.name);
  }
}

function loadManifest(src) {
  const buf = src.read(MANIFEST);
  if (buf === null) cannot(`${MANIFEST}: missing`);
  let m;
  try {
    m = JSON.parse(buf.toString("utf8"));
  } catch (e) {
    cannot(`${MANIFEST}: not JSON (${e.message})`);
  }
  if (m.schema !== 1) cannot(`${MANIFEST}: schema must be 1`);
  if (!Number.isInteger(m.codexListMax) || m.codexListMax <= 0) cannot(`${MANIFEST}: codexListMax must be a positive integer`);
  if (!Array.isArray(m.rows)) cannot(`${MANIFEST}: rows must be an array`);
  const names = new Set();
  const named = new Map();
  const claim = (file, who) => {
    if (named.has(file)) cannot(`${MANIFEST}: ${file} is named by two rows (${named.get(file)}, ${who})`);
    named.set(file, who);
  };
  m.rows.forEach((r, i) => {
    const tag = `row ${i} (${r && r.name ? r.name : "no name"})`;
    if (!r || typeof r !== "object") cannot(`${MANIFEST}: ${tag} is not an object`);
    if (typeof r.name !== "string" || !r.name) cannot(`${MANIFEST}: ${tag} has no name`);
    if (!NAME_RE.test(r.name) || r.name.length > 64) cannot(`${MANIFEST}: ${tag}: bad name`);
    if (names.has(r.name)) cannot(`${MANIFEST}: ${tag}: duplicate name`);
    names.add(r.name);
    if (!SHARES.includes(r.share)) cannot(`${MANIFEST}: ${tag}: unknown share ${JSON.stringify(r.share)}`);
    if (typeof r.source !== "string" || !r.source) cannot(`${MANIFEST}: ${tag} has no source`);
    claim(r.source, r.name);
    if (r.share === "claude-only") validateClaudeOnlyRow(r, tag);
    else validateSharedRow(r, tag, claim);
  });
  return m;
}

function workspaceLimit(src) {
  const buf = src.read(DESIGN_TEST);
  if (buf === null) cannot(`${DESIGN_TEST}: missing`);
  const lines = buf.toString("utf8").split("\n").filter((l) => l.includes("WORKSPACE_SKILLS="));
  if (lines.length !== 1) cannot(`${DESIGN_TEST}: need exactly one line containing WORKSPACE_SKILLS=, found ${lines.length}`);
  if (!/^WORKSPACE_SKILLS=[0-9]+$/.test(lines[0])) cannot(`${DESIGN_TEST}: the WORKSPACE_SKILLS line must be exactly WORKSPACE_SKILLS=<digits>`);
  return Number(lines[0].split("=")[1]);
}

function pluginFolder(source) {
  const m = /^((?:marketplace\/)?plugins\/[^/]+)\/skills\//.exec(source);
  return m ? m[1] : null;
}

function stubFor(row, parsed, template) {
  const descLine = row.description === undefined ? parsed.descLine : `description: ${JSON.stringify(row.description)}`;
  const head = ["---", `name: ${row.name}`, descLine];
  if (parsed.manual) head.push("disable-model-invocation: true");
  head.push("---");
  const comment = `<!-- generated by scripts/agents-md/skills.mjs from ${row.source} (sha256 ${sha256(parsed.buf)}); edit the source, then run: node scripts/agents-md/skills.mjs --write -->`;
  let body = template.split("{source}").join(row.source).split("{name}").join(row.name);
  const plugin = pluginFolder(row.source);
  if (plugin) body += `\n\`\${CLAUDE_PLUGIN_ROOT}\` is \`${plugin}\`.\n`;
  return `${head.join("\n")}\n${comment}\n\n${body}`;
}

const cell = (s) => String(s).replace(/\|/g, "\\|");

function tableFor(entries) {
  const lines = [
    "Generated by `node scripts/agents-md/skills.mjs --write` from `scripts/agents-md/skills-manifest.json`; edit the manifest, not this table.",
    "",
    PLUGIN_NOTE,
    "",
    "| skill | source | Codex | Antigravity | note |",
    "|---|---|---|---|---|",
  ];
  for (const e of [...entries].sort((a, b) => (a.row.name < b.row.name ? -1 : 1))) {
    const r = e.row;
    const claudeOnly = r.share === "claude-only";
    const notes = [];
    if (claudeOnly) notes.push(`claude-only (${r.reason}): ${r.why}`);
    else if (r.why) notes.push(r.why);
    if (e.manual) notes.push("manual-only");
    lines.push(
      `| ${cell(r.name)} | \`${cell(r.source)}\` | ${claudeOnly ? "no" : "yes"} | ${!claudeOnly && r.antigravity ? "yes" : "no"} | ${cell(notes.join("; "))} |`,
    );
  }
  return lines.join("\n") + "\n";
}

function buildPlan(src) {
  const manifest = loadManifest(src);
  const templateBuf = src.read(TEMPLATE);
  if (templateBuf === null) cannot(`${TEMPLATE}: missing`);
  const template = templateBuf.toString("utf8");
  const limit = workspaceLimit(src);
  const compat = src.read(COMPAT);
  if (compat === null) cannot(`${COMPAT}: missing`);
  const text = compat.toString("utf8");
  const starts = text.split(START).length - 1;
  const ends = text.split(END).length - 1;
  if (starts !== 1 || ends !== 1 || text.indexOf(START) > text.indexOf(END)) {
    cannot(`${COMPAT}: needs exactly one ${START} before one ${END}`);
  }
  const entries = [];
  const wanted = new Map();
  for (const row of manifest.rows) {
    const entry = { row, parsed: null, manual: false };
    entries.push(entry);
    if (row.share === "generated") {
      entry.parsed = parseSource(src, row.source, "a generated row's");
      entry.manual = entry.parsed.manual;
      const shown = row.description === undefined ? entry.parsed.descValue : row.description;
      if (shown.length > DESC_MAX) {
        cannot(`${row.source}: the stub for ${row.name} would carry a ${shown.length}-character description, over the ${DESC_MAX} the description cap allows; give its manifest row a shorter "description"`);
      }
      const dir = `${SKILLS_DIR}/${row.name}`;
      wanted.set(`${dir}/SKILL.md`, stubFor(row, entry.parsed, template));
      if (entry.manual) wanted.set(`${dir}/agents/openai.yaml`, POLICY);
    } else if (row.share === "authored") {
      entry.parsed = parseSource(src, row.source, "an authored row's");
      entry.manual = entry.parsed.manual;
      if (entry.parsed.name !== row.name) cannot(`${row.source}: name: must be ${row.name}`);
      if (row.covers !== undefined) {
        const cov = parseSource(src, row.covers, "a covered command's");
        if (cov.manual) cannot(`${row.covers}: ${row.name} covers a manual-only command; its folder would need a policy file the generator never writes`);
      }
    } else {
      const buf = src.read(row.source);
      if (buf === null) cannot(`${row.source}: a claude-only row's source is missing`);
      entry.manual = isManual(frontMatter(buf), row.source);
    }
  }
  const before = text.slice(0, text.indexOf(START) + START.length);
  const after = text.slice(text.indexOf(END));
  const exclude = manifest.rows
    .filter((r) => r.share !== "claude-only" && r.antigravity === false)
    .map((r) => r.name)
    .sort();
  return {
    manifest,
    entries,
    wanted,
    limit,
    compatWanted: `${before}\n${tableFor(entries)}${after}`,
    skillsJsonWanted: { exclude },
  };
}

function compareSkillFolders(plan, src, onDisk, fail) {
  const known = new Set();
  for (const row of plan.manifest.rows) {
    const dir = `${SKILLS_DIR}/${row.name}`;
    known.add(row.name);
    if (row.share === "claude-only") {
      const present = src.files(dir);
      if (present.length) fail(dir, `${row.name} is claude-only and must have no copy; run --write to delete the files, then remove the folder`);
      else if (onDisk && src.dirs(SKILLS_DIR).includes(row.name)) fail(dir, `${row.name} is claude-only; remove the empty folder`);
      continue;
    }
    if (row.share !== "generated") continue;
    const allowed = new Set([`${dir}/SKILL.md`]);
    if (plan.wanted.has(`${dir}/agents/openai.yaml`)) allowed.add(`${dir}/agents/openai.yaml`);
    for (const f of src.files(dir)) {
      if (allowed.has(f)) continue;
      if (f === `${dir}/agents/openai.yaml`) fail(f, "the source is not manual-only, so this policy file is not wanted; run --write to delete it");
      else fail(f, "an extra file in a generated folder; remove it");
    }
  }
  for (const d of src.dirs(SKILLS_DIR)) {
    if (known.has(d)) continue;
    if (onDisk && d.startsWith("source-command-")) continue;
    fail(`${SKILLS_DIR}/${d}`, "no manifest row names this folder; remove it or add its row");
  }
}

function compareSourceFiles(manifest, src, fail) {
  const named = new Set();
  for (const r of manifest.rows) {
    named.add(r.source);
    if (r.covers) named.add(r.covers);
  }
  for (const f of [...src.files(".claude/commands"), ...src.files(".claude/skills")]) {
    const isSource = SOURCE_ROOTS.slice(0, 2).some((re) => re.test(f));
    if (isSource && !named.has(f)) fail(f, `no manifest row names it; add a row to ${MANIFEST}`);
  }
}

function compare(plan, src, onDisk) {
  const fails = [];
  const fail = (path, msg) => fails.push(`${path}: ${msg}`);
  const { manifest } = plan;

  for (const [path, want] of plan.wanted) {
    const have = src.read(path);
    if (have === null) fail(path, "missing; run: node scripts/agents-md/skills.mjs --write");
    else if (have.toString("utf8") !== want) fail(path, "differs from the generated output; edit the source, then run: node scripts/agents-md/skills.mjs --write");
  }

  compareSkillFolders(plan, src, onDisk, fail);
  compareSourceFiles(manifest, src, fail);

  const haveCompat = src.read(COMPAT);
  if (haveCompat === null || haveCompat.toString("utf8") !== plan.compatWanted) {
    fail(COMPAT, "the agents-skills table differs; run: node scripts/agents-md/skills.mjs --write");
  }

  const wantJson = plan.skillsJsonWanted;
  const haveJson = src.read(SKILLS_JSON);
  let same = false;
  if (haveJson !== null) {
    try {
      same = JSON.stringify(JSON.parse(haveJson.toString("utf8"))) === JSON.stringify(wantJson);
    } catch {
      same = false;
    }
  }
  if (!same) fail(SKILLS_JSON, `differs; edit it by hand (never the generator) to:\n${JSON.stringify(wantJson, null, 2)}`);

  const agy = manifest.rows.filter((r) => r.share !== "claude-only" && r.antigravity === true).length;
  if (agy > plan.limit) fail(MANIFEST, `${agy} Antigravity rows exceed WORKSPACE_SKILLS=${plan.limit} in ${DESIGN_TEST}; mark one false`);

  let size = 0;
  for (const e of plan.entries) {
    if (e.row.share === "claude-only") continue;
    const shown = e.row.description === undefined ? e.parsed.descValue : e.row.description;
    size += e.row.name.length + shown.length;
  }
  if (size > manifest.codexListMax) fail(MANIFEST, `copies' names and descriptions total ${size} characters, over codexListMax ${manifest.codexListMax}`);

  return fails;
}

function writeAll(root, plan, src) {
  const put = (path, text) => {
    const full = join(root, path);
    mkdirSync(dirname(full), { recursive: true });
    writeFileSync(full, text);
  };
  for (const [path, text] of plan.wanted) {
    const have = src.read(path);
    if (have === null || have.toString("utf8") !== text) put(path, text);
  }
  for (const row of plan.manifest.rows) {
    const dir = `${SKILLS_DIR}/${row.name}`;
    if (row.share === "generated") {
      const policy = `${dir}/agents/openai.yaml`;
      if (!plan.wanted.has(policy) && existsSync(join(root, policy))) rmSync(join(root, policy));
    } else if (row.share === "claude-only") {
      for (const f of [`${dir}/SKILL.md`, `${dir}/agents/openai.yaml`]) {
        if (existsSync(join(root, f))) rmSync(join(root, f));
      }
    }
  }
  const have = src.read(COMPAT);
  if (have === null || have.toString("utf8") !== plan.compatWanted) put(COMPAT, plan.compatWanted);
}

function main(argv) {
  let mode = null;
  let index = false;
  let root = resolve(HERE, "../..");
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--write" || a === "--check") {
      if (mode) cannot(USAGE);
      mode = a;
    } else if (a === "--index") index = true;
    else if (a === "--root") {
      if (!argv[i + 1]) cannot(USAGE);
      root = resolve(argv[++i]);
    } else cannot(USAGE);
  }
  if (!mode || (mode === "--write" && index)) cannot(USAGE);

  const finish = (fails) => {
    for (const f of fails) console.error(f);
    return fails.length ? 1 : 0;
  };
  if (mode === "--check") {
    const src = index ? indexSource(root) : diskSource(root);
    return finish(compare(buildPlan(src), src, !index));
  }
  const disk = diskSource(root);
  writeAll(root, buildPlan(disk), disk);
  const after = diskSource(root);
  return finish(compare(buildPlan(after), after, true));
}

try {
  process.exit(main(process.argv.slice(2)));
} catch (e) {
  console.error(`skills.mjs: ${e instanceof Cannot ? e.message : e.stack}`);
  process.exit(2);
}
