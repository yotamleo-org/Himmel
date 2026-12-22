#!/usr/bin/env bash
set -u

if ! command -v node >/dev/null 2>&1; then
  echo "openrouter-read-fence: DENIED - node is required to evaluate the fence (failing closed)" >&2
  exit 2
fi

read -r -d '' FENCE_JS <<'EOF' || true
const fs = require("fs"), path = require("path"), cp = require("child_process");
const SEP = path.sep;
function deny(why) {
  process.stderr.write("openrouter-read-fence: DENIED - " + why + " (the OpenRouter lane never reads PHI, private vault or egress-denylisted paths)\n");
  process.exit(2);
}
const lc = (s) => s.toLowerCase();
const under = (c, r) => { const a = lc(c), b = lc(r); return a === b || a.startsWith(b.endsWith(SEP) ? b : b + SEP); };
const strictlyUnder = (r, c) => { const a = lc(r), b = lc(c); return a !== b && a.startsWith(b.endsWith(SEP) ? b : b + SEP); };
let raw = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (d) => { raw += d; }).on("end", () => {
  try { main(); } catch (e) { deny("internal error: " + ((e && e.message) || e)); }
});
process.stdin.on("error", () => deny("unreadable payload"));

function main() {
  let P;
  try { P = JSON.parse(raw); } catch (_) { deny("malformed payload JSON"); }
  if (!P || typeof P !== "object" || Array.isArray(P) || typeof P.tool_name !== "string") deny("payload is not a tool-call object");
  const ti = P.tool_input;
  if (ti !== undefined && (ti === null || typeof ti !== "object" || Array.isArray(ti))) deny("malformed tool_input");
  const home = process.env.HOME;
  if (!home || !path.isAbsolute(home)) deny("HOME is not an absolute path");

  function canon(abs) {
    let cur = path.parse(abs).root, hops = 0;
    const queue = abs.slice(cur.length).split(SEP).filter(Boolean);
    while (queue.length) {
      const c = queue.shift();
      if (c === ".") continue;
      if (c === "..") { cur = path.dirname(cur); continue; }
      const n = path.join(cur, c);
      let st;
      try { st = fs.lstatSync(n); } catch (_) { cur = n; continue; }
      if (st.isSymbolicLink()) {
        if (++hops > 40) deny("symlink loop");
        const t = fs.readlinkSync(n);
        const tp = path.isAbsolute(t) ? t : cur + SEP + t;
        cur = path.parse(tp).root;
        queue.unshift(...tp.slice(cur.length).split(SEP).filter(Boolean));
      } else cur = n;
    }
    return cur;
  }
  const expand = (p) => {
    if (p === "~" || p.startsWith("~/")) p = home + p.slice(1);
    return p.replace(/\$\{HOME\}|\$HOME(?![A-Za-z0-9_])/g, home);
  };
  const abs = (p, base) => canon(path.isAbsolute(p) ? p : base + SEP + p);

  function readRoots(file) {
    let st;
    try { st = fs.statSync(file); } catch (e) {
      if (e && e.code === "ENOENT") return [];
      return deny("guard config " + file + " is unreadable");
    }
    if (!st.isFile()) deny("guard config " + file + " is not a readable file");
    let text;
    try { text = fs.readFileSync(file, "utf8"); } catch (_) { return deny("guard config " + file + " is unreadable"); }
    return text.split(/\r?\n/).map((s) => s.trim()).filter(Boolean).map((s) => s.replace(/\/+$/, "") || "/").map((s) => abs(expand(s), "/"));
  }
  const cfg = path.join(home, ".config", "claude-glm");
  const phi = readRoots(path.join(cfg, "phi-roots"));
  const denyList = readRoots(path.join(cfg, "egress-denylist"));
  const vaults = [];
  for (const k of ["LUNA_VAULT_PATH", "LUNA_VAULT"]) {
    const v = process.env[k];
    if (v) vaults.push(abs(expand(v), "/"));
  }

  function vaultRootOf(c) {
    for (const v of vaults) if (under(c, v)) return v;
    for (let a = c; ; a = path.dirname(a)) {
      try { if (fs.statSync(path.join(a, ".obsidian")).isDirectory()) { vaults.push(a); return a; } } catch (_) {}
      if (path.dirname(a) === a) return null;
    }
  }
  function privateVault(c) {
    const v = vaultRootOf(c);
    if (!v) return false;
    const rel = c.slice(v.length).split(SEP).filter(Boolean);
    return !(rel.length >= 1 && rel[0] === "handovers");
  }
  function salusMarked(c) {
    if (c.split(SEP).some((x) => lc(x) === ".salus")) return true;
    for (let a = c; ; a = path.dirname(a)) {
      if (fs.existsSync(path.join(a, ".salus"))) return true;
      if (path.dirname(a) === a) return false;
    }
  }
  function reason(c) {
    if (salusMarked(c) || privateVault(c)) return "path is under a .salus marker or a private Luna vault area (only <vault>/handovers is readable)";
    for (const r of phi) if (under(c, r)) return "path is under a phi-roots entry";
    for (const r of denyList) if (under(c, r)) return "path is under an egress-denylist entry";
    return null;
  }
  function containsDenied(c) {
    for (const r of vaults.concat(phi, denyList)) if (strictlyUnder(r, c)) return true;
    return false;
  }
  const SCAN_ENTRIES = 100000, SCAN_MS = 6000;
  function trackedFixture(d) {
    const safe = ["-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "core.hooksPath=/dev/null", "--no-pager", "--no-optional-locks"];
    const git = (a) => cp.execFileSync("git", ["-C", d, ...safe, ...a], { encoding: "utf8", timeout: 2000, stdio: ["ignore", "pipe", "ignore"], env: { PATH: process.env.PATH || "/usr/bin:/bin", GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null" } });
    try {
      git(["ls-files", "--error-unmatch", "-z", "--", ".obsidian"]);
      if (!/^templates\/[^/]+\/$|(^|\/)(fixtures?|vault-fixture)\/$/.test(git(["rev-parse", "--show-prefix"]).trim())) return false;
      if (/^160000 /m.test(git(["ls-files", "-s", "--", "."]))) return false;
      return git(["ls-files", "-z", "--others", "--", "."]) === "";
    } catch (_) { return false; }
  }
  function reach(dir, what, rawPath) {
    const t0 = Date.now(), seen = new Set([dir]), queue = [dir];
    let n = 0;
    const hit = (found) => deny(what + ": a recursive search of " + JSON.stringify(rawPath) + " would reach " + found);
    while (queue.length) {
      const d = queue.pop();
      let ents;
      try { ents = fs.readdirSync(d, { withFileTypes: true }); } catch (_) { continue; }
      for (const e of ents) {
        if (++n > SCAN_ENTRIES || Date.now() - t0 > SCAN_MS) deny(what + ": " + JSON.stringify(rawPath) + " is too large to verify free of PHI or private-vault content; search a narrower path");
        const full = d + SEP + e.name;
        if (lc(e.name) === ".salus") hit("a .salus marked workspace");
        let isDir = e.isDirectory();
        let real = full;
        if (e.isSymbolicLink()) {
          real = canon(full);
          try { isDir = fs.statSync(real).isDirectory(); } catch (_) { isDir = false; }
          if (reason(real) || (isDir && containsDenied(real))) hit("a protected path through a symlink");
        }
        if (!isDir) continue;
        if (e.name === ".obsidian" && !trackedFixture(d)) hit("a vault known by its .obsidian marker");
        if (e.name === ".git" || e.name === "node_modules") continue;
        if (!seen.has(real)) { seen.add(real); queue.push(real); }
      }
    }
  }
  const noHome = (p) => p.replace(/\$\{HOME\}|\$HOME(?![A-Za-z0-9_])/g, "");
  const tilde = (q) => (q === "~" || q.startsWith("~/")) ? home + q.slice(1) : q;
  function check(rawPath, base, what, listing, globbing, literal, deep) {
    const variants = literal ? [tilde(rawPath), expand(rawPath)] : [expand(rawPath)];
    for (const v of new Set(variants)) {
      let p = v;
      if (/[$`]/.test(literal ? noHome(p) : p)) deny(what + ": path " + JSON.stringify(rawPath) + " uses a shell expansion the fence cannot resolve");
      const meta = globbing ? /[*?[{]/.exec(p) : null;
      let dirTarget = listing;
      if (meta) {
        if (/(^|\/)\.\.(\/|$)/.test(p.slice(meta.index))) deny(what + ": traversal after a wildcard in " + JSON.stringify(rawPath));
        p = p.slice(0, meta.index);
        p = p.slice(0, p.lastIndexOf("/") + 1) || ".";
        dirTarget = true;
      }
      const c = abs(p, base);
      const why = reason(c);
      if (why) deny(what + ": " + why + " - " + JSON.stringify(rawPath));
      if (dirTarget) {
        let isDir = !!meta;
        try { isDir = isDir || fs.statSync(c).isDirectory(); } catch (_) {}
        if (isDir && containsDenied(c)) deny(what + ": directory " + JSON.stringify(rawPath) + " contains a PHI, private-vault or denylisted root");
        if (isDir && deep) reach(c, what, rawPath);
      }
    }
  }

  const input = ti || {};
  const cwdRaw = typeof P.cwd === "string" && path.isAbsolute(P.cwd) ? P.cwd : process.cwd();
  const cwd = canon(cwdRaw);
  const cwdWhy = reason(cwd);
  if (cwdWhy) deny("session cwd " + JSON.stringify(cwdRaw) + ": " + cwdWhy);

  const tool = P.tool_name;
  const deep = tool === "Grep" || tool === "Glob";
  const listing = deep || tool === "Bash";
  for (const k of ["file_path", "notebook_path", "path"]) {
    if (input[k] === undefined) continue;
    if (typeof input[k] !== "string") deny("malformed tool_input." + k);
    check(input[k], cwd, tool, listing, false, true, deep);
  }
  if ((tool === "Grep" || tool === "Glob") && typeof input.path !== "string" && containsDenied(cwd)) {
    deny(tool + ": a search from the cwd would reach a PHI, private-vault or denylisted root");
  }
  if (deep && typeof input.path !== "string" && !(tool === "Glob" && typeof input.pattern === "string")) reach(cwd, tool, cwdRaw);
  if (tool === "Glob" && typeof input.pattern === "string") {
    const base = typeof input.path === "string" ? abs(expand(input.path), cwd) : cwd;
    check(input.pattern, base, tool, true, true, false, deep);
  }
  if (tool === "Grep" && typeof input.glob === "string" && /(^|\/)\.\.(\/|$)/.test(input.glob)) deny("Grep: traversal in the glob filter");
  if (tool === "Bash" && input.command !== undefined) {
    if (typeof input.command !== "string") deny("malformed tool_input.command");
    const toks = input.command.replace(/["']/g, "").split(/[\s;|&<>()`=:]+/).filter(Boolean);
    for (const t of toks) check(t, cwd, "Bash", true, true, false, false);
  }
  process.exit(0);
}
EOF

node -e "$FENCE_JS"
rc=$?
[ "$rc" -eq 0 ] && exit 0
exit 2
