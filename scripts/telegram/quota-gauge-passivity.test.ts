import { expect, test } from "bun:test";
import { readFileSync, existsSync, readdirSync } from "node:fs";
import { join } from "node:path";

const REPO_ROOT = join(import.meta.dir, "..", "..");

function code(path: string): string {
  return readFileSync(path, "utf8").replace(/\/\/[^\n]*/g, "").replace(/\/\*[\s\S]*?\*\//g, "");
}

test("AC10 passivity: quota-gauge.ts + quota-gauge-codex.ts reach no arm/dispatch/spawn symbol", () => {
  const FORBIDDEN = /arm-resume|runSession|spawn-glm|schtasks|\brouter\b|\bdispatch\b/;
  for (const f of ["quota-gauge.ts", "quota-gauge-codex.ts"]) {
    expect(FORBIDDEN.test(code(join(REPO_ROOT, "scripts", "telegram", f)))).toBe(false);
  }
});

test("AC10 passivity: WS9's auto-arm-on-cap.sh added lines reach no arm/spawn/schedule symbol", () => {
  const hookSrc = readFileSync(
    join(REPO_ROOT, "scripts", "hooks", "auto-arm-on-cap.sh"),
    "utf8",
  );
  const ws9: string[] = [];
  let inBlock = false;
  for (const line of hookSrc.split("\n")) {
    if (/# >>> WS9-QUOTA-GAUGE/.test(line)) { inBlock = true; continue; }
    if (/# <<< WS9-QUOTA-GAUGE/.test(line)) { inBlock = false; continue; }
    if (inBlock) ws9.push(line.replace(/#.*/, ""));
  }
  expect(ws9.length).toBeGreaterThan(0);
  const FORBIDDEN = /arm-resume|spawn-glm|\bspawn\b|schtasks|\bat\b\s|runSession|\brouter\b|\bdispatch\b/;
  const offenders = ws9.filter((l) => FORBIDDEN.test(l));
  expect(offenders).toEqual([]);
});

test("AC9 no new always-on surface (no hook registration / poller / standalone codex command)", () => {
  for (const f of ["quota-gauge.ts", "quota-gauge-codex.ts"]) {
    expect(/while\s*\(\s*true\s*\)|setInterval/.test(code(join(REPO_ROOT, "scripts", "telegram", f)))).toBe(false);
  }
  const settings = join(REPO_ROOT, ".claude", "settings.json");
  if (existsSync(settings)) expect(/quota-gauge/i.test(readFileSync(settings, "utf8"))).toBe(false);
  const cmds = join(REPO_ROOT, ".claude", "commands");
  if (existsSync(cmds)) {
    const names = readdirSync(cmds).join(" ");
    expect(/codex.*usage|quota-gauge/i.test(names)).toBe(false);
  }
});
