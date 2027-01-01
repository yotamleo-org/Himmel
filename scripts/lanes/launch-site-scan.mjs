#!/usr/bin/env node
// Scan scripts/ for every place that execs (or emits a command line
// that execs) `claude`, and report the ones that apply no plugin profile.
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";

if (["-h", "--help"].includes(process.argv[2])) {
  process.stdout.write(`launch-site-scan.mjs - places under scripts/ that start Claude Code without a plugin profile.

usage: launch-site-scan.mjs [repo-root] [--guard]      default: the current directory

Prints path:line: text for each place.
  --guard  the places that start an interactive session and carry no launch-guard-ok mark

A place is covered by --settings, WORKER_SESSION_PROFILE_SETTINGS, profile-settings.sh or a comment
launch-profile-ok: <reason> near the launch (12 lines before to 3 after). With --guard only a comment
launch-guard-ok: <reason> there covers it.
The same mark with -file covers the whole file.

exit: 0 the list is printed; with --guard: 0 none, 1 found;
      2 only this help, so it never reads as clean
`);
  process.exit(2);
}
const args = process.argv.slice(2);
const GUARD = args.includes("--guard");
const root = args.find((a) => !a.startsWith("--")) || process.cwd();
const SITE = new RegExp(
  String.raw`(?<![\w./-])(claude|"?\$\{?[A-Za-z_]*(CLAUDE|LAUNCHER)[A-Za-z_]*\}?"?)\s+(-p\b|--print|--bg|--settings|--model|--dangerously|--permission|--append|-n\b|--name)` +
    String.raw`|spawn(Sync)?\(\s*["']claude["']` +
    String.raw`|(?<![\w./-])claude\s+("\$|\$\{?q_)|\}claude\s`,
);
const COVER = /--settings|WORKER_SESSION_PROFILE_SETTINGS|profile-settings\.sh|launch-profile-ok:/;
const FILE_OK = /launch-profile-ok-file:/;
const SKIP_DIR = new Set(["node_modules", "dist", "fixtures", ".git"]);
const EXT = /\.(sh|ts|mjs|js|ps1)$/;
const GUARD_EXT = /\.(sh|ts|mjs|js|ps1|py)$/;
const GUARD_OK = /launch-guard-ok:/;
const GUARD_FILE_OK = /launch-guard-ok-file:/;
const PRINT_FLAG = /(?<![\w-])(-p|--print)(?![\w-])/;

function* walk(dir, ext = EXT) {
  for (const n of readdirSync(dir)) {
    if (SKIP_DIR.has(n)) continue;
    const p = join(dir, n);
    const st = statSync(p);
    if (st.isDirectory()) yield* walk(p, ext);
    else if (ext.test(n) && !/^test-|\.test\./.test(n)) yield p;
  }
}

if (GUARD) {
  let found = 0;
  for (const f of walk(join(root, "scripts"), GUARD_EXT)) {
    const lines = readFileSync(f, "utf8").split("\n");
    if (lines.some((l) => GUARD_FILE_OK.test(l))) continue;
    lines.forEach((l, i) => {
      const t = l.trim();
      if (t.startsWith("#") || t.startsWith("//")) return;
      const m = SITE.exec(l);
      if (!m) return;
      if (/`claude|claude --model (for|pin)|quota_gauge_row claude/.test(l)) return;
      const stmt = l.slice(m.index).split(/;|&&|\|\|?/)[0];
      if (PRINT_FLAG.test(stmt)) return;
      const win = lines.slice(Math.max(0, i - 12), i + 4).join("\n");
      if (GUARD_OK.test(win)) return;
      console.log(`${relative(root, f)}:${i + 1}: ${t.slice(0, 120)}`);
      found++;
    });
  }
  process.exit(found ? 1 : 0);
}

for (const f of walk(join(root, "scripts"))) {
  if (relative(root, f).split("\\").join("/").startsWith("scripts/vm/install-check/")) continue;
  const lines = readFileSync(f, "utf8").split("\n");
  if (lines.some((l) => FILE_OK.test(l))) continue;
  lines.forEach((l, i) => {
    const t = l.trim();
    if (t.startsWith("#") || t.startsWith("//")) return;
    if (!SITE.test(l)) return;
    if (/`claude|claude --model (for|pin)|quota_gauge_row claude/.test(l)) return;
    const win = lines.slice(Math.max(0, i - 12), i + 4).join("\n");
    if (COVER.test(win)) return;
    console.log(`${relative(root, f)}:${i + 1}: ${t.slice(0, 120)}`);
  });
}
