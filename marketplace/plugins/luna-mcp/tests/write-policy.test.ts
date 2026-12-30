import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { pathToFileURL } from "node:url";
import { Denied, parseRelPath, type PolicyScope } from "../src/paths.js";
import { checkWritePath, createSecretScan, findCaseVariant, newControlCharacters, ScanUnavailable } from "../src/write-policy.js";
import { buildFixture, plantedToken, put, REPO_ROOT, scratch, WRITE_ACCEPTED, WRITE_REFUSED, withScanConfig } from "./helpers.js";

const SCOPE: PolicyScope = { vault: true, roles: ["reader"], allowHandoversRead: false };
const TEMPLATE = join(REPO_ROOT, "templates/luna-second-brain");

async function vault(t: TestContext): Promise<string> {
  const fx = await buildFixture(t);
  const luna = fx.roots.get("luna") as string;
  await put(luna, "Clippings/old.md", "old\n");
  return luna;
}

const check = async (root: string, path: string): Promise<void> => checkWritePath(root, parseRelPath(path), SCOPE);

describe("write paths", () => {
  it("refuses every path of the table and accepts the others", async (t) => {
    const root = await vault(t);
    for (const path of WRITE_REFUSED) await assert.rejects(check(root, path), Denied, path);
    for (const path of WRITE_ACCEPTED) await check(root, path);
  });

  it("names what is wrong", async (t) => {
    const root = await vault(t);
    for (const [path, kind] of [["docs/x.md", "template-owned"], ["readme.md", "template-owned"], ["_templates/x.md", "template-owned"], ["30-Resources/plain.md/x.md", "not-a-folder"], ["NewTop/x.md", "new-top-folder"], ["link-out.md", "symlink"]] as const) {
      await assert.rejects(check(root, path), (e: unknown) => e instanceof Denied && e.kind === kind, path);
    }
  });

  it("refuses every note the vault template claims", async (t) => {
    const hook = await readFile(join(TEMPLATE, "scripts/hooks/check-pr-lane-staged.sh"), "utf8");
    const upgrade = await readFile(join(TEMPLATE, "scripts/upgrade.sh"), "utf8");
    const lane = /^lane='(.*)'$/m.exec(hook)?.[1] ?? assert.fail("no lane pattern");
    const classify = /^classify\(\) \{\n[\s\S]*?\n\}$/m.exec(upgrade)?.[0] ?? assert.fail("no classify function");
    const notes = (await readdir(TEMPLATE, { recursive: true })).filter((p) => p.endsWith(".md"));
    assert.ok(notes.length > 10);
    const script = `${classify}\nlane=$1\nshift\nfor p; do if [[ "$p" =~ $lane ]] || [ "$(classify "$p")" != skip ]; then printf '%s\\n' "$p"; fi; done`;
    const { BASH_BIN } = (await import(pathToFileURL(join(REPO_ROOT, "scripts/lanes/tests/lib/resolve-bash.mjs")).href)) as { BASH_BIN: string };
    const claimed = execFileSync(BASH_BIN, ["-c", script, "_", lane, ...notes], { encoding: "utf8" }).split("\n").filter(Boolean);
    assert.ok(claimed.includes("CLAUDE.md") && claimed.some((p) => p.startsWith("_Templates/")), claimed.join(","));
    const root = await scratch(t);
    for (const path of claimed) await put(root, path, "x\n");
    for (const path of claimed) {
      await assert.rejects(check(root, path), (e: unknown) => e instanceof Denied && ["template-owned", "dot-segment", "kernel"].includes(e.kind), path);
    }
  });

  it("finds a name that differs only in case, folders too", async (t) => {
    const root = await vault(t);
    assert.equal(await findCaseVariant(root, ["30-resources", "Plain.md"]), "30-Resources");
    assert.equal(await findCaseVariant(root, ["30-RESOURCES", "new.md"]), "30-Resources");
    assert.equal(await findCaseVariant(root, ["30-Resources", "Plain.md"]), "30-Resources/plain.md");
    assert.equal(await findCaseVariant(root, ["30-Resources", "plain.md"]), null);
    assert.equal(await findCaseVariant(root, ["30-Resources", "new", "x.md"]), null);
  });

  it("takes a long s as an s", async (t) => {
    const root = await scratch(t);
    await put(root, "notes/news.md", "x\n");
    assert.equal(await findCaseVariant(root, ["notes", "new\u017f.md"]), "notes/news.md");
    await put(root, "notes/\u1e61.md", "x\n");
    assert.equal(await findCaseVariant(root, ["notes", "\u1e9b.md"]), "notes/\u1e61.md");
  });

  it("takes the two spellings of an accented name as one, folders too", async (t) => {
    const root = await scratch(t);
    const decomposed = "Cafe\u0301";
    await put(root, `${decomposed}/${decomposed}.md`, "x\n");
    assert.equal(await findCaseVariant(root, ["Caf\u00e9", "new.md"]), decomposed);
    assert.equal(await findCaseVariant(root, [decomposed, "caf\u00e9.md"]), `${decomposed}/${decomposed}.md`);
  });
});

describe("control characters", () => {
  it("finds new ones and tolerates the ones the old text had", () => {
    for (const char of ["\u0000", "\u001b", "\r", "\u0085"]) assert.equal(newControlCharacters("a\n", `a${char}b\n`), true, JSON.stringify(char));
    assert.equal(newControlCharacters("a\r\nb\n", "a\rb\n"), true);
    assert.equal(newControlCharacters("", "a\tb\nc\u200f\n"), false);
    assert.equal(newControlCharacters("a\u001bb\n", "a\u001bbc\n"), false);
    assert.equal(newControlCharacters("a\u001bb\n", "a\u001bb\u001b\n"), true);
  });
});

describe("secret scan", () => {
  async function config(t: TestContext): Promise<string> {
    const root = await scratch(t);
    await withScanConfig(root);
    return join(root, ".gitleaks.toml");
  }

  it("reports a planted token and tolerates one the old text had", async (t) => {
    const scan = createSecretScan(await config(t));
    const token = plantedToken();
    const text = `key: ${token}\n`;
    const found = await scan.newFindings("", text);
    assert.equal(found.length, 1);
    assert.ok(!found.join("").includes(token));
    assert.deepEqual(await scan.newFindings(text, `${text}more\n`), []);
    assert.deepEqual(await scan.newFindings("", "plain note\n"), []);
    assert.equal((await scan.newFindings("", `key: ${token} # gitleaks:allow\n`)).length, 1);
  });

  it("is unavailable without gitleaks or with a config it cannot read", async (t) => {
    const good = await config(t);
    const bad = join(await scratch(t), ".gitleaks.toml");
    await assert.rejects(createSecretScan(bad).newFindings("", "x\n"), ScanUnavailable);
    const path = process.env["PATH"];
    t.after(() => {
      process.env["PATH"] = path;
    });
    process.env["PATH"] = await scratch(t);
    await assert.rejects(createSecretScan(good).newFindings("", "x\n"), ScanUnavailable);
  });
});
