import fs from "node:fs";
import { randomUUID } from "node:crypto";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

const USAGE = "usage: clear-retired-harness-entries.sh [--apply] [--without-codex] [--root <checkout>]\n";
const BACKSTOP_KEY = "himmel-antigravity-backstop";

let apply = false;
let withCodex = true;
let root = process.env.HIMMEL_CLEAR_RETIRED_ROOT || "";
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--apply") apply = true;
    else if (a === "--dry-run") apply = false;
    else if (a === "--without-codex") withCodex = false;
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
const claudeHome = process.env.CLAUDE_CONFIG_DIR || path.join(home, ".claude");

const WIN_DRIVE = /^[A-Za-z]:[\\/]/;
const WIN_UNC = /^\\\\/;
const WSL_MOUNT = /^\/mnt\/[a-z]\//;
const RETIRED_SCRIPTS = /^(.*?)[\\/]scripts[\\/]hermes(?=[\\/]|$)/;
const RETIRED_NAME = /hermes|claudex/i;
const ADAPTER = /[\\/]scripts[\\/]hooks[\\/]antigravity-hook-adapter\.sh$/;
const BUS = "himmel-bus";
const BUS_PLUGIN = "himmel-bus@himmel";
const BUS_DIR = /[\\/]marketplace[\\/]plugins[\\/]himmel-bus$/;
const GONE_HOOK = "(?:bus-deliver-hook|bus-deliver-sessionstart|claudex-inbox-hook|claudex-inbox-sessionstart)[.]sh";
const HOOKS_DIR = "(?:[^\"'`\\s;&|<>]*[\\\\/])?scripts[\\\\/]hooks[\\\\/]";
const GONE_SCRIPT = new RegExp("(?:^|[\\\\/\\s\"'=])" + GONE_HOOK + "(?![A-Za-z0-9._-])");
const quoted = (body) => `(?:"${body}"|'${body}'|${body})`;
const GONE_WORD = new RegExp("^" + quoted(HOOKS_DIR + GONE_HOOK) + "$");
const HOOK_WORDS = "((?: +" + quoted(HOOKS_DIR + "[A-Za-z0-9._-]+[.]sh") + ")+)";
const RUNNER = quoted(HOOKS_DIR + "run-hook-with-bash[.]js") + "(?: --chain(?: --lifecycle| --entry-timeout-s=[1-9][0-9]*)?)?";
const RUN_NODE = quoted("(?:[^\"'`\\s;&|<>]*[\\\\/])?scripts[\\\\/]lib[\\\\/]run-node[.]sh");
const SHIPPED_FORMS = [
    new RegExp("^(?:(?:exec )?bash )?" + HOOK_WORDS.replace(" +", " *") + "$"),
    new RegExp("^node " + RUNNER + HOOK_WORDS + "$"),
    new RegExp(`^if \\[ -f ${RUN_NODE} \\]; then (?:command -p sh|sh|[.]) ${RUN_NODE} ${RUNNER}${HOOK_WORDS}; else node ${RUNNER}${HOOK_WORDS}; fi$`),
];

function withoutGoneScripts(command) {
    for (const form of SHIPPED_FORMS) {
        const m = form.exec(command);
        if (!m) continue;
        const lists = m.slice(1).map((words) => words.trim().split(/ +/));
        if (lists.some((words) => words.join(" ") !== lists[0].join(" "))) return null;
        const living = lists[0].filter((word) => !GONE_WORD.test(word));
        if (living.length === 0) return "";
        if (form === SHIPPED_FORMS[0]) return null;
        return command.split(m[1]).join(" " + living.join(" "));
    }
    return null;
}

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

function backup(file) {
    let n = 1;
    while (lstatOrNull(`${file}.bak${n}`)) n++;
    const bak = `${file}.bak${n}`;
    fs.copyFileSync(file, bak, fs.constants.COPYFILE_EXCL);
    return bak;
}

function writeKeepingMode(file, text) {
    const mode = fs.statSync(file).mode & 0o777;
    const tmp = `${file}.himmel-tmp-${randomUUID()}`;
    const fd = fs.openSync(tmp, "wx", 0o600);
    try {
        fs.writeFileSync(fd, text);
        fs.fchmodSync(fd, mode);
        fs.renameSync(tmp, file);
    } finally {
        fs.closeSync(fd);
        fs.rmSync(tmp, { force: true });
    }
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
    const busServer = sections.some((s) => s.header && s.header.parts.join("\n") === "mcp_servers\n" + BUS
        && lines.slice(s.start + 1, s.end).some((line) => !/^\s*#/.test(line) && /^[^#]*[\\/]marketplace[\\/]+plugins[\\/]+himmel-bus["']/.test(line)));
    for (const s of sections) {
        if (!s.header || s.header.array) continue;
        const p = s.header.parts;
        if (p[0] === "mcp_servers" && p[1] === BUS) {
            if (busServer) drop.push({ s, what: "MCP server table " + p.join("."), cls: "retired" });
            else notes.push("kept, may be yours: MCP server " + BUS + " in " + file);
            continue;
        }
        if (p[0] === "plugins" && p[1] === BUS_PLUGIN) {
            drop.push({ s, what: "plugin table " + BUS_PLUGIN, cls: "retired" });
            continue;
        }
        let kind = null;
        let key = "";
        if (p[0] === "hooks" && p[1] === "state" && p.length >= 3) [kind, key] = ["hook record", p[2]];
        else if (p[0] === "projects" && p.length >= 2) [kind, key] = ["project trust", p[1]];
        const owner = kind === "hook record" && p.length === 3 && retiredScriptOwner(key);
        const body = lines.slice(s.start + 1, s.end);
        const fields = body.filter((line) => !/^\s*(#|$)/.test(line));
        const generated = fields.length === 1 && /^\s*trusted_hash\s*=\s*["']sha256:[a-zA-Z0-9]+["']\s*$/.test(fields[0]);
        if (owner && generated) drop.push({ s, what: "hook record of a retired script in " + owner, cls: "retired" });
        else if (kind && RETIRED_NAME.test(key)) notes.push("kept, may be yours: " + kind + " " + key + " in " + file);
    }
    if (drop.length === 0) return;
    const dead = new Set();
    for (const { s } of drop) {
        dead.add(s.start);
        for (let i = s.start + 1; i < s.end; i++) if (!/^\s*(#|$)/.test(lines[i])) dead.add(i);
    }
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

function prune(node, items, event, removed) {
    if (Array.isArray(node)) {
        const out = [];
        for (const entry of node) {
            if (entry && typeof entry === "object" && !Array.isArray(entry) && typeof entry.command === "string") {
                const adapter = backstopCommandPath(entry.command);
                if (adapter !== null && entry.type === "command" && entry.command.endsWith(" --event " + event)
                    && isWindowsPath(adapter) && ADAPTER.test(adapter)) {
                    removed.add(entry);
                    items.push({ what: `backstop hook ${adapter}`, cls: "windows" });
                    continue;
                }
                out.push(entry);
            } else if (entry && typeof entry === "object" && Array.isArray(entry.hooks)) {
                const before = items.length;
                const inner = prune(entry.hooks, items, event, removed);
                if (items.length === before) out.push(entry);
                else if (inner.length > 0) out.push({ ...entry, hooks: inner });
                else removed.add(entry);
            } else out.push(entry);
        }
        return out;
    }
    return node;
}

function omitEntriesKeepingSource(text, data, removed, replaced = new Map()) {
    const tokens = [...text.matchAll(/"(?:\\.|[^"\\])*"|[{}\[\],:]|[^\s{}\[\],:"]+/g)];
    let i = 0;
    function visit(value) {
        const first = tokens[i++];
        if (first[0] !== "{" && first[0] !== "[") return first[0];
        let start = first.index + 1;
        const entries = [];
        let index = 0;
        while (!/^[}\]]$/.test(tokens[i][0])) {
            let key = index++;
            if (first[0] === "{") {
                key = JSON.parse(tokens[i++][0]);
                i++;
            }
            const prefix = text.slice(start, tokens[i].index);
            const child = value[key];
            const visited = visit(child);
            const raw = key === "command" && replaced.has(value) ? JSON.stringify(replaced.get(value)) : visited;
            const separator = tokens[i];
            if (!removed.has(child)) entries.push(prefix + raw + text.slice(tokens[i - 1].index + tokens[i - 1][0].length, separator.index));
            if (separator[0] !== ",") break;
            start = separator.index + 1;
            i++;
        }
        const last = tokens[i++];
        return first[0] + (index ? entries.join(",") : text.slice(start, last.index)) + last[0];
    }
    return text.slice(0, tokens[0].index) + visit(data) + text.slice(tokens[i - 1].index + 1);
}

function readJsonObject(file, scopeRoot) {
    const link = symlinkInChain(file, scopeRoot);
    if (link) {
        notes.push(`refused: symlink at ${link} on the path to ${file}, left alone`);
        return null;
    }
    const text = readText(file);
    if (text === null) return null;
    let data;
    try {
        data = JSON.parse(text);
    } catch {
        notes.push(`malformed JSON object in ${file}, left alone`);
        return null;
    }
    if (!data || typeof data !== "object" || Array.isArray(data)) {
        notes.push(`malformed JSON object in ${file}, left alone`);
        return null;
    }
    return { text, data };
}

function planHooksJson(file, scopeRoot) {
    const read = readJsonObject(file, scopeRoot);
    if (!read) return;
    const { text, data } = read;
    const spec = data[BACKSTOP_KEY];
    if (!spec || typeof spec !== "object" || Array.isArray(spec)) return;
    const items = [];
    const removed = new Set();
    for (const event of ["SessionStart", "PreToolUse", "PostToolUse", "Stop"]) {
        const entries = spec[event];
        if (!Array.isArray(entries) || !entries.length) continue;
        if (!prune(entries, items, event, removed).length) removed.add(entries);
    }
    if (items.length === 0) return;
    if (Object.values(spec).every((v) => removed.has(v))) removed.add(spec);
    const next = omitEntriesKeepingSource(text, data, removed);
    JSON.parse(next);
    changes.push({ file, was: text, items, next });
}

function isObject(value) {
    return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

function planRemovedParts(file, scopeRoot) {
    const read = readJsonObject(file, scopeRoot);
    if (!read) return;
    const { text, data } = read;
    const items = [];
    const removed = new Set();
    const drop = (table, key, what) => {
        if (!table[key] || typeof table[key] !== "object") table[key] = {};
        removed.add(table[key]);
        items.push({ what, cls: "retired" });
    };
    if (isObject(data.enabledPlugins) && Object.hasOwn(data.enabledPlugins, BUS_PLUGIN)) {
        drop(data.enabledPlugins, BUS_PLUGIN, "plugin " + BUS_PLUGIN);
    }
    const server = isObject(data.mcpServers) ? data.mcpServers[BUS] : undefined;
    if (server !== undefined) {
        const args = Array.isArray(server?.args) ? server.args : [];
        if (args.some((a) => typeof a === "string" && BUS_DIR.test(a))) drop(data.mcpServers, BUS, "MCP server " + BUS);
        else notes.push("kept, may be yours: MCP server " + BUS + " in " + file);
    }
    const replaced = new Map();
    for (const [event, groups] of Object.entries(isObject(data.hooks) ? data.hooks : {})) {
        if (!Array.isArray(groups)) continue;
        for (const group of groups) {
            if (!Array.isArray(group?.hooks)) continue;
            for (const hook of group.hooks) {
                if (typeof hook?.command !== "string" || !GONE_SCRIPT.test(hook.command)) continue;
                const left = withoutGoneScripts(hook.command);
                if (left === null) {
                    notes.push(`kept, may be yours: a ${event} hook in ${file} names a removed script, edit it by hand`);
                } else if (left === "") {
                    removed.add(hook);
                    items.push({ what: `${event} hook of a removed script`, cls: "retired" });
                } else {
                    replaced.set(hook, left);
                    items.push({ what: `removed script in a ${event} hook chain`, cls: "retired" });
                }
            }
            if (group.hooks.length && group.hooks.every((h) => removed.has(h))) removed.add(group);
        }
        if (groups.length && groups.every((g) => removed.has(g))) removed.add(groups);
    }
    const next = items.length ? omitEntriesKeepingSource(text, data, removed, replaced) : text;
    if (items.length === 0) return;
    JSON.parse(next);
    changes.push({ file, was: text, items, next });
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
    const groups = data.hooks?.BeforeTool;
    if (!Array.isArray(groups) || groups.length !== 1 || Object.keys(data.hooks).length !== 1) return false;
    const hooks = groups[0]?.hooks;
    if (!Array.isArray(hooks) || hooks.length !== 1 || Object.keys(groups[0]).length !== 1) return false;
    const hook = hooks[0];
    if (hook?.type !== "command" || Object.keys(hook).length !== 2 || typeof hook.command !== "string") return false;
    return isWindowsPath(hook.command) && /[\\/]graphify[.]exe hook gemini$/.test(hook.command);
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
                links.filter(ours).forEach((link) => fs.unlinkSync(link));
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
            const bak = backup(settings);
            process.stdout.write("BACKUP      : " + shown(settings) + " -> " + path.basename(bak) + "\n");
            fs.unlinkSync(settings);
            if (isEmptyRealDir(geminiDir)) fs.rmdirSync(geminiDir);
        });
    }
    if (items.length === 0) return;
    changes.push({ file: repo, items, run: () => removers.forEach((fn) => fn()) });
}

if (withCodex) {
    planConfigToml(path.join(codexHome, "config.toml"));
    nameKeptRules(path.join(codexHome, "rules", "default.rules"));
    planRemovedParts(path.join(codexHome, "hooks.json"), codexHome);
}

const providers = path.join(t3Home, "userdata", "providers", "antigravity");
const providersStat = lstatOrNull(providers);
if (!symlinkInChain(providers, t3Home) && providersStat && providersStat.isDirectory() && !providersStat.isSymbolicLink()) {
    for (const name of fs.readdirSync(providers).sort()) {
        const dir = path.join(providers, name);
        const st = lstatOrNull(dir);
        if (st && st.isDirectory() && !st.isSymbolicLink()) {
            planHooksJson(path.join(dir, "config", "hooks.json"), providers);
            planRemovedParts(path.join(dir, "config", "mcp_config.json"), providers);
        }
    }
}
planHooksJson(path.join(home, ".gemini", "config", "hooks.json"), home);
planRemovedParts(path.join(home, ".gemini", "config", "mcp_config.json"), home);
planRemovedParts(process.env.CLAUDE_USER_SETTINGS || path.join(claudeHome, "settings.json"), claudeHome);
planRemovedParts(path.join(process.env.CLAUDE_CONFIG_DIR || home, ".claude.json"), process.env.CLAUDE_CONFIG_DIR || home);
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
            const bak = backup(change.file);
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
