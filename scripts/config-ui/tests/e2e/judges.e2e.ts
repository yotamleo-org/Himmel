// Journey: on a phone, the Judges page says each pull request's answer in plain words and opens the whole paper with one tap.
import { test, expect } from "@playwright/test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";

const PAPERS = [
  { id: "made-up-1", repo: "demo", pr: 412, branch: "feat/made-up-export-a-calendar-with-a-very-long-branch-name-that-has-to-wrap", verdict: "NO-GO", cause: "defect", model: "made-up-model", writtenAt: "2026-10-01T12:00:00Z",
    points: [{ kind: "why", text: "the export drops every event that repeats, so a weekly meeting shows once", state: "open" },
      { kind: "repair", text: "expand repeats before writing, in src/export/calendar-file-writer.ts", state: "open" },
      { kind: "place", text: "src/export/calendar-file-writer-with-a-path-long-enough-to-break.ts:118", state: "open" }] },
  { id: "made-up-2", repo: "demo", pr: 411, branch: "fix/made-up-colours", verdict: "GO", cause: null, model: "made-up-model", writtenAt: "2026-09-30T09:00:00Z",
    points: [{ kind: "leftover", text: "ACME-12 the second colour list", state: "filed" }] },
];
const stub = (dir: string) => {
  const cli = join(dir, "judges-stub.mjs");
  writeFileSync(cli, [
    "const [op] = process.argv.slice(2);",
    'if (op === "list") console.log(' + JSON.stringify(JSON.stringify(PAPERS)) + ");",
    'else process.stdout.write("# VERDICT made up\\n\\nnote: the whole paper, with one-very-long-unbroken-token-' + "x".repeat(120) + '\\n");',
  ].join("\n"));
  return { CONFIG_UI_JUDGES_CLI: cli };
};

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

test("the Judges page reads on a narrow dark screen and one tap shows the whole paper", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  h = await boot({}, { seedState: stub });
  await page.goto(h.url + "&page=judges");
  const cards = page.locator("#main article.jp");
  await expect(cards).toHaveCount(2);
  await expect(cards.first()).toContainText("The judge said no: something in the change has to be fixed.");
  await expect(cards.nth(1)).toContainText("The judge said yes.");
  await expect(cards.nth(1)).toContainText("ticket filed");
  const wide = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(await wide()).toBe(0);
  expect(await page.evaluate(() => document.documentElement.dataset.theme ?? "dark")).toBe("dark");
  if (process.env.SHOT_DIR) await page.screenshot({ path: join(process.env.SHOT_DIR, "judges-list-390.png"), fullPage: true });
  await cards.first().locator("summary").click();
  await expect(cards.first().locator("pre")).toContainText("the whole paper");
  expect(await wide()).toBe(0);
  if (process.env.SHOT_DIR) await page.screenshot({ path: join(process.env.SHOT_DIR, "judges-paper-390.png"), fullPage: true });
});
