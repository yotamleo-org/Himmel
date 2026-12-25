import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

const USAGE = "usage: clear-retired-harness-entries.sh [--apply] [--root <checkout>]\n";
const BACKSTOP_KEY = "himmel-antigravity-backstop";

let apply = false;
let root = process.env.HIMMEL_CLEAR_RETIRED_ROOT || "";
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--apply") apply = true;
    else if (a === "--dry-run") apply = false;
    else if (a === "--root") root = argv[++i] || "";
    else if (a === "-h" || a === "--help") {
        process.stdout.write(USAGE);
        process.exit(0);
    } else {
        process.stderr.write(`clear-retired-harness-entries: unknown argument: ${a}\n${USAGE}`);
        process.exit(2);
    }
}

const home = process.env.HOME || os.homedir();
const codexHome = process.env.CODEX_HOME || path.join(home, ".codex");
const t3Home = process.env.T3CODE_HOME || path.join(home, ".t3");

const WIN_DRIVE = /^[A-Za-z]:[\\/]/;
const WIN_UNC = /^\\\\/;
const WSL_MOUNT = /^\/mnt\/[a-z]\//;
const RETIRED_SCRIPTS = /^(.*?)[\\/]scripts[\\/]hermes(?=[\\/]|$)/;
const RETIRED_NAME = /hermes|claudex/i;
const ADAPTER = /[\\/]scripts[\\/]hooks[\\/]antigravity-hook-adapter\.sh$/;

function isWindowsPath(text) {
    return WIN_DRIVE.test(text) || WIN_UNC.test(text) || WSL_MOUNT.test(text);
}

function retiredScriptOwner(text) {
    const m = RETIRED_SCRIPTS.exec(text);
    if (!m || !path.isAbsolute(m[1])) return null;
    return fs.existsSync(path.join(m[1], "scripts", "himmel-update.sh")) ? m[1] : null;
}

const changes = [];
const notes = [];
let removedCount = 0;
let errors = 0;

function backupPath(file) {
    let n = 1;
    while (fs.existsSync(`${file}.bak${n}`)) n++;
    return `${file}.bak${n}`;
}

function writeKeepingMode(file, text) {
    const mode = fs.statSync(file).mode & 0o7777;
    const tmp = `${file}.himmel-tmp-${process.pid}`;
    fs.writeFileSync(tmp, text, { mode });
    fs.renameSync(tmp, file);
}

function symlinkInChain(file, stopAt) {
    for (let p = file; p.length > stopAt.length && p !== path.dirname(p); p = path.dirname(p)) {
        try {
            if (fs.lstatSync(p).isSymbolicLink()) return p;
        } catch {
            return null;
        }
    }
    return null;
}

function readText(file) {
    let st;
    try {
        st = fs.lstatSync(file);
    } catch {
        return null;
    }
    if (st.isSymbolicLink()) {
        notes.push(`refused: ${file} is a symlink, left alone`);
        return null;
    }
    if (!st.isFile()) return null;
    return fs.readFileSync(file, "utf8");
}

function splitLines(text) {
    const lines = text.split("\n");
    const endsWithNewline = lines.length > 1 && lines[lines.length - 1] === "";
    if (endsWithNewline) lines.pop();
    return { lines, endsWithNewline };
}

function joinLines(lines, endsWithNewline) {
    if (lines.length === 0) return "";
    return lines.join("\n") + (endsWithNewline ? "\n" : "");
}

function parseHeader(line) {
    let i = 0;
    const n = line.length;
    const ws = () => {
        while (i < n && (line[i] === " " || line[i] === "\t")) i++;
    };
    ws();
    if (line[i] !== "[") return null;
    i++;
    let array = false;
    if (line[i] === "[") {
        array = true;
        i++;
    }
    const parts = [];
    for (;;) {
        ws();
        let part;
        if (line[i] === "'") {
            const end = line.indexOf("'", i + 1);
            if (end < 0) return null;
            part = line.slice(i + 1, end);
            i = end + 1;
        } else if (line[i] === '"') {
            let j = i + 1;
            while (j < n && line[j] !== '"') {
                if (line[j] === "\\") j++;
                j++;
            }
            if (j >= n) return null;
            try {
                part = JSON.parse(line.slice(i, j + 1));
            } catch {
                return null;
            }
            i = j + 1;
        } else {
            const m = /^[A-Za-z0-9_-]+/.exec(line.slice(i));
            if (!m) return null;
            part = m[0];
            i += part.length;
        }
        parts.push(part);
        ws();
        if (line[i] === ".") {
            i++;
            continue;
        }
        break;
    }
    if (line[i] !== "]") return null;
    i++;
    if (array) {
        if (line[i] !== "]") return null;
        i++;
    }
    ws();
    const rest = line.slice(i).replace(/\r$/, "");
    if (rest !== "" && !rest.startsWith("#")) return null;
    return { array, parts };
}

function scanValueState(line, st) {
    let i = 0;
    while (i < line.length) {
        if (st.multi) {
            let end = i;
            while (end < line.length && !line.startsWith(st.multi, end)) end += st.multi === '"""' && line[end] === "\\" ? 2 : 1;
            if (end >= line.length) return;
            i = end + 3;
            while (i < end + 5 && line[i] === st.multi[0]) i++;
            st.multi = null;
            continue;
        }
        const c = line[i];
        if (c === "#") return;
        if (line.startsWith('"""', i) || line.startsWith("'''", i)) {
            st.multi = line.slice(i, i + 3);
            i += 3;
            continue;
        }
        if (c === '"') {
            i++;
            while (i < line.length && line[i] !== '"') {
                if (line[i] === "\\") i++;
                i++;
            }
            i++;
            continue;
        }
        if (c === "'") {
            i++;
            while (i < line.length && line[i] !== "'") i++;
            i++;
            continue;
        }
        if (c === "[" || c === "{") st.depth++;
        else if (c === "]" || c === "}") st.depth--;
        i++;
    }
}

function tomlSections(lines) {
    const sections = [{ start: 0, header: null }];
    const st = { depth: 0, multi: null };
    lines.forEach((line, idx) => {
        if (st.depth === 0 && !st.multi) {
            const header = parseHeader(line);
            if (header) {
                sections.push({ start: idx, header });
                st.depth = 0;
                return;
            }
        }
        scanValueState(line, st);
    });
    sections.forEach((s, k) => {
        s.end = k + 1 < sections.length ? sections[k + 1].start : lines.length;
    });
    return sections;
}

function planConfigToml(file) {
    const text = readText(file);
    if (text === null) return;
    const { lines, endsWithNewline } = splitLines(text);
    const sections = tomlSections(lines);
    const drop = [];
    for (const s of sections) {
        if (!s.header || s.header.array) continue;
        const p = s.header.parts;
        let kind = null;
        let key = "";
        if (p[0] === "hooks" && p[1] === "state" && p.length >= 3) [kind, key] = ["hook record", p[2]];
        else if (p[0] === "projects" && p.length >= 2) [kind, key] = ["project trust", p[1]];
        const owner = kind && retiredScriptOwner(key);
        if (owner) drop.push({ s, what: `${kind} of a retired script in ${owner}`, cls: "retired" });
        else if (kind && RETIRED_NAME.test(key)) notes.push(`kept, may be yours: ${kind} ${key} in ${file}`);
    }
    if (drop.length === 0) return;
    const dead = new Set();
    for (const d of drop) for (let i = d.s.start; i < d.s.end; i++) dead.add(i);
    const kept = lines.filter((_, i) => !dead.has(i));
    changes.push({ file, was: text, items: drop.map((d) => ({ what: d.what, cls: d.cls })), next: joinLines(kept, endsWithNewline) });
}

function nameKeptRules(file) {
    const text = readText(file);
    if (text === null) return;
    const count = text.split("\n").filter((line) => !line.trimStart().startsWith("#") && RETIRED_NAME.test(line)).length;
    if (count) notes.push(`kept, may be yours: ${count} approval rule(s) naming a retired tool in ${file}`);
}

function backstopCommandPath(command) {
    const m = /^exec bash '(.*)' --event [A-Za-z]+$/.exec(command);
    return m ? m[1] : null;
}

function prune(node, items) {
    if (Array.isArray(node)) {
        const out = [];
        for (const entry of node) {
            if (entry && typeof entry === "object" && !Array.isArray(entry) && typeof entry.command === "string") {
                const adapter = backstopCommandPath(entry.command);
                if (adapter !== null && isWindowsPath(adapter) && ADAPTER.test(adapter)) {
                    items.push({ what: `backstop hook ${adapter}`, cls: "windows" });
                    continue;
                }
                out.push(entry);
            } else if (entry && typeof entry === "object" && Array.isArray(entry.hooks)) {
                const before = items.length;
                const inner = prune(entry.hooks, items);
                if (items.length === before) out.push(entry);
                else if (inner.length > 0) out.push({ ...entry, hooks: inner });
            } else out.push(entry);
        }
        return out;
    }
    return node;
}

function planHooksJson(file, scopeRoot) {
    const link = symlinkInChain(file, scopeRoot);
    if (link) {
        notes.push(`refused: symlink at ${link} on the path to ${file}, left alone`);
        return;
    }
    const text = readText(file);
    if (text === null) return;
    let data;
    try {
        data = JSON.parse(text);
    } catch {
        notes.push(`malformed JSON object in ${file}, left alone`);
        return;
    }
    if (!data || typeof data !== "object" || Array.isArray(data)) {
        notes.push(`malformed JSON object in ${file}, left alone`);
        return;
    }
    const spec = data[BACKSTOP_KEY];
    if (!spec || typeof spec !== "object" || Array.isArray(spec)) return;
    const items = [];
    for (const event of Object.keys(spec)) {
        if (!Array.isArray(spec[event])) continue;
        const next = prune(spec[event], items);
        if (next.length === 0) delete spec[event];
        else spec[event] = next;
    }
    if (items.length === 0) return;
    if (Object.keys(spec).length === 0) delete data[BACKSTOP_KEY];
    changes.push({ file, was: text, items, next: `${JSON.stringify(data, null, 2)}\n` });
}

function isTracked(repo, rel) {
    const r = spawnSync("git", ["-C", repo, "ls-files", "-z", "--", rel], { encoding: "utf8" });
    if (r.status !== 0) return null;
    return r.stdout.length > 0;
}

function isEmptyRealDir(abs) {
    try {
        const st = fs.lstatSync(abs);
        return st.isDirectory() && fs.readdirSync(abs).length === 0;
    } catch {
        return false;
    }
}

function lstatOrNull(abs) {
    try {
        return fs.lstatSync(abs);
    } catch {
        return null;
    }
}

function graphifyHooksOnly(abs) {
    let data;
    try {
        data = JSON.parse(fs.readFileSync(abs, "utf8"));
    } catch {
        return false;
    }
    if (!data || typeof data !== "object" || Array.isArray(data)) return false;
    if (Object.keys(data).some((k) => k !== "hooks")) return false;
    const commands = [];
    const walk = (v) => {
        if (Array.isArray(v)) v.forEach(walk);
        else if (v && typeof v === "object") {
            for (const [k, item] of Object.entries(v)) {
                if (k === "command" && typeof item === "string") commands.push(item);
                else walk(item);
            }
        }
    };
    walk(data);
    if (commands.length === 0 || !commands.every((c) => /graphify/i.test(c))) return false;
    return commands.every((c) => {
        const first = c.trim().match(/^(?:"([^"]+)"|'([^']+)'|(\S+))/);
        const exe = (first && (first[1] || first[2] || first[3])) || "";
        return /\.exe$/i.test(exe) || WIN_DRIVE.test(exe);
    });
}

function planLeftovers(repo) {
    if (!repo || !fs.existsSync(path.join(repo, ".git"))) return;
    const probe = isTracked(repo, ".");
    if (probe === null) {
        notes.push(`${repo} is not a git checkout, leftovers not checked`);
        return;
    }
    const items = [];
    const removers = [];
    const skills = path.join(repo, ".agents", "skills");
    let names = [];
    try {
        names = fs.readdirSync(skills).filter((n) => n.startsWith("source-command-")).sort();
    } catch {
        names = [];
    }
    for (const n of names) {
        const abs = path.join(skills, n);
        if (!symlinkInChain(abs, repo) && isEmptyRealDir(abs) && isTracked(repo, `.agents/skills/${n}`) === false) {
            items.push({ what: `empty folder .agents/skills/${n}`, cls: "leftover" });
            removers.push(() => fs.rmdirSync(abs));
        }
    }
    const agents = path.join(repo, ".codex", "agents");
    if (!symlinkInChain(agents, repo) && isEmptyRealDir(agents) && isTracked(repo, ".codex/agents") === false) {
        items.push({ what: "empty folder .codex/agents", cls: "leftover" });
        removers.push(() => fs.rmdirSync(agents));
    }
    const oldDir = path.join(repo, ".hermes");
    const oldSkills = path.join(oldDir, "skills");
    const skillsStat = lstatOrNull(oldDir)?.isDirectory() ? lstatOrNull(oldSkills) : null;
    if (skillsStat) {
        const bases = [repo, fs.realpathSync(repo)].map((r) => path.join(r, ".agents", "skills"));
        const ours = (link) => {
            if (!lstatOrNull(link)?.isSymbolicLink() || isTracked(repo, path.relative(repo, link)) !== false) return false;
            const target = path.resolve(fs.realpathSync(path.dirname(link)), fs.readlinkSync(link));
            return bases.some((b) => target === b || target.startsWith(b + path.sep));
        };
        let links = [];
        if (skillsStat.isSymbolicLink()) links = [oldSkills];
        else if (skillsStat.isDirectory()) links = fs.readdirSync(oldSkills).sort().map((n) => path.join(oldSkills, n));
        if (!skillsStat.isSymbolicLink() && skillsStat.isDirectory()) {
            for (const link of links.filter((l) => !ours(l))) notes.push(`kept, may be yours: ${link}`);
        }
        links = links.filter(ours);
        for (const link of links) items.push({ what: `old skill link ${path.basename(link)}`, cls: "retired" });
        if (links.length > 0) {
            removers.push(() => {
                links.forEach((link) => fs.unlinkSync(link));
                if (isEmptyRealDir(oldSkills)) fs.rmdirSync(oldSkills);
                if (isEmptyRealDir(oldDir)) fs.rmdirSync(oldDir);
            });
        }
    }
    const geminiDir = path.join(repo, ".gemini");
    const settings = path.join(geminiDir, "settings.json");
    const setStat = lstatOrNull(settings);
    if (setStat && setStat.isFile() && !symlinkInChain(settings, repo) && isTracked(repo, ".gemini/settings.json") === false && graphifyHooksOnly(settings)) {
        const siblings = fs.readdirSync(geminiDir).filter((n) => /^settings\.json(?:~|\.(?:bak|backup|orig)(?:\.[^/]*)?|\.[^/]*\.bak)$/.test(n));
        items.push({ what: "file .gemini/settings.json (graphify hooks of the retired platform)", cls: "windows" });
        for (const n of siblings) notes.push(`kept, may be yours: ${path.join(geminiDir, n)}`);
        removers.push(() => {
            fs.unlinkSync(settings);
            if (isEmptyRealDir(geminiDir)) fs.rmdirSync(geminiDir);
        });
    }
    if (items.length === 0) return;
    changes.push({ file: repo, items, run: () => removers.forEach((fn) => fn()) });
}

planConfigToml(path.join(codexHome, "config.toml"));
nameKeptRules(path.join(codexHome, "rules", "default.rules"));

const providers = path.join(t3Home, "userdata", "providers", "antigravity");
const providersStat = lstatOrNull(providers);
if (providersStat && providersStat.isDirectory() && !providersStat.isSymbolicLink()) {
    for (const name of fs.readdirSync(providers).sort()) {
        const dir = path.join(providers, name);
        const st = lstatOrNull(dir);
        if (st && st.isDirectory() && !st.isSymbolicLink()) planHooksJson(path.join(dir, "config", "hooks.json"), providers);
    }
}
planHooksJson(path.join(home, ".gemini", "config", "hooks.json"), home);
planLeftovers(root);

process.stdout.write(`==> retired harness entries${apply ? "" : " (dry run: nothing is changed; add --apply to remove)"}\n`);

function shown(file) {
    if (file === root) return "<checkout>";
    if (file.startsWith(providers + path.sep)) return `<agy>${file.slice(providers.length)}`;
    if (file.startsWith(home + path.sep)) return `~${file.slice(home.length)}`;
    return file;
}

for (const change of changes) {
    const isRepo = change.file === root && change.run;
    const label = (item) => `${shown(change.file)}: ${item.what} [${item.cls}]`;
    if (!apply) {
        for (const item of change.items) process.stdout.write(`WOULD REMOVE: ${label(item)}\n`);
        removedCount += change.items.length;
        continue;
    }
    try {
        if (isRepo) change.run();
        else {
            const bak = backupPath(change.file);
            fs.copyFileSync(change.file, bak);
            process.stdout.write(`BACKUP      : ${shown(change.file)} -> ${path.basename(bak)}\n`);
            if (fs.readFileSync(change.file, "utf8") !== change.was) throw new Error("it changed while being cleared, left alone; run again");
            writeKeepingMode(change.file, change.next);
        }
        for (const item of change.items) process.stdout.write(`REMOVED     : ${label(item)}\n`);
        removedCount += change.items.length;
    } catch (err) {
        errors++;
        process.stderr.write(`WARN        : could not clear ${change.file}: ${err.message}\n`);
    }
}

for (const note of notes) process.stdout.write(`NOTE        : ${note}\n`);

if (errors > 0) {
    process.stdout.write(`FAILED: ${errors} file(s) could not be cleared; the others were.\n`);
    process.exit(1);
}
if (removedCount === 0) process.stdout.write("OK: nothing to remove.\n");
else if (apply) process.stdout.write(`OK: removed ${removedCount} retired entr${removedCount === 1 ? "y" : "ies"}. A second run reports nothing to remove.\n`);
else process.stdout.write(`dry run: ${removedCount} retired entr${removedCount === 1 ? "y" : "ies"} would be removed. Re-run with --apply.\n`);
