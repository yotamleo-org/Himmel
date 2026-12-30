import { execFile } from "node:child_process";
import { lstat, readdir, realpath } from "node:fs/promises";
import { join } from "node:path";
import { toLf } from "./note-edit.js";
import { checkSegments, Denied, type PolicyScope } from "./paths.js";

const TEMPLATE_FOLDERS = new Set(["_templates", "docs"]);
const TEMPLATE_ROOT_FILES = new Set(["claude.md", "_claude.md", "agents.md", "readme.md"]);
const CONTROLS = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g;
const SCAN_TIMEOUT_MS = 20_000;
const SCAN_BUFFER_BYTES = 16 * 1024 * 1024;

const codeOf = (e: unknown): string => (e as NodeJS.ErrnoException).code ?? "";

export async function checkWritePath(root: string, segments: readonly string[], scope: PolicyScope): Promise<void> {
  checkSegments(segments, scope);
  const name = segments[segments.length - 1];
  if (name === undefined || !/\.md$/i.test(name)) throw new Denied("not-markdown");
  const first = (segments[0] as string).toLowerCase();
  if ((segments.length === 1 ? TEMPLATE_ROOT_FILES : TEMPLATE_FOLDERS).has(first)) throw new Denied("template-owned");
  let current = await realpath(root);
  for (let i = 0; i < segments.length; i++) {
    current = join(current, segments[i] as string);
    let st;
    try {
      st = await lstat(current);
    } catch (e) {
      if (codeOf(e) === "ENAMETOOLONG") throw new Denied("bad-path");
      if (codeOf(e) !== "ENOENT") throw e;
      if (i === 0 && segments.length > 1) throw new Denied("new-top-folder");
      return;
    }
    if (st.isSymbolicLink()) throw new Denied("symlink");
    if (i < segments.length - 1) {
      if (!st.isDirectory()) throw new Denied("not-a-folder");
    } else if (!st.isFile()) {
      throw new Denied("not-found");
    }
  }
}

export const foldName = (name: string): string => name.normalize("NFD").replaceAll("\u017f", "s").normalize("NFC").toLowerCase();

export async function findCaseVariant(root: string, segments: readonly string[]): Promise<string | null> {
  let dir = root;
  for (let i = 0; i < segments.length; i++) {
    let names: string[];
    try {
      names = await readdir(dir);
    } catch (e) {
      if (codeOf(e) === "ENOENT" || codeOf(e) === "ENOTDIR") return null;
      throw e;
    }
    const wanted = segments[i] as string;
    if (!names.includes(wanted)) {
      const other = names.find((n) => foldName(n) === foldName(wanted));
      return other === undefined ? null : [...segments.slice(0, i), other].join("/");
    }
    dir = join(dir, wanted);
  }
  return null;
}

function controlCounts(text: string): Map<string, number> {
  const counts = new Map<string, number>();
  for (const [char] of text.matchAll(CONTROLS)) counts.set(char, (counts.get(char) ?? 0) + 1);
  return counts;
}

export function newControlCharacters(oldText: string, newText: string): boolean {
  const before = controlCounts(toLf(oldText));
  return [...controlCounts(newText)].some(([char, count]) => count > (before.get(char) ?? 0));
}

export class ScanUnavailable extends Error {}

export interface SecretScan {
  newFindings(oldText: string, newText: string): Promise<string[]>;
}

interface Finding {
  RuleID: string;
  Secret: string;
}

export function createSecretScan(configFile: string): SecretScan {
  const args = ["stdin", "--no-banner", "--ignore-gitleaks-allow", "--report-format", "json", "--report-path", "-", "-c", configFile];
  const findings = (text: string): Promise<Finding[]> =>
    new Promise((resolve, reject) => {
      const child = execFile("gitleaks", args, { cwd: "/", timeout: SCAN_TIMEOUT_MS, maxBuffer: SCAN_BUFFER_BYTES }, (error, stdout) => {
        let report: unknown;
        try {
          report = JSON.parse(stdout);
        } catch {
          reject(new ScanUnavailable("gitleaks gave no report"));
          return;
        }
        if (!Array.isArray(report) || (error !== null && (error.code !== 1 || report.length === 0))) reject(new ScanUnavailable("gitleaks failed"));
        else resolve(report as Finding[]);
      });
      child.stdin?.on("error", () => reject(new ScanUnavailable("gitleaks took no input")));
      child.stdin?.end(text);
    });
  const keyOf = (f: Finding): string => JSON.stringify([f.RuleID, f.Secret]);
  return {
    async newFindings(oldText, newText) {
      const found = await findings(newText);
      if (found.length === 0) return [];
      const before = new Set((await findings(oldText)).map(keyOf));
      return found.filter((f) => !before.has(keyOf(f))).map((f) => f.RuleID);
    },
  };
}
