// record-pages.sh runs it.
import { test } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { bootAgui } from "./agui-fixtures";
import { boot } from "./fixtures";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
const SIZES = { wide: { width: 1280, height: 900 }, phone: { width: 390, height: 844 } };

test.use({ launchOptions: { executablePath: process.env.CHROMIUM }, colorScheme: "dark" });

const config = async (operatorView: string) => {
  const h = await boot({}, { jiraCopy: true, seedState: (dir) =>
  ({ ...JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "top"], { encoding: "utf8" })).env, HIMMEL_STATUS_OPERATOR_VIEW: operatorView }) });
  const vault = join(h.home, "vault"), conf = join(h.home, ".himmel");
  for (const dir of [vault, conf]) mkdirSync(dir, { recursive: true });
  writeFileSync(join(conf, "himmel.conf"), `LUNA_VAULT_PATH=${vault}\n`, { flag: "a" });
  return h;
};

for (const address of process.env.RECORD_PAGES!.split("\n")) {
  test(`pictures of ${address}`, async ({ page }) => {
    const plain = address.startsWith("plain:"), target = address.replace(/^plain:/, ""), [name, query] = target.split("?");
    const fleet = name === "fleet";
    const h = fleet ? await bootAgui("", { fleet: true }) : await config(plain ? "off" : "on");
    try {
      await page.goto(fleet && query ? `${h.url}&${query}` : h.url);
      if (!fleet) await page.evaluate((to) => { location.hash = `#/${to}`; }, target);
      for (const [size, viewport] of Object.entries(SIZES)) {
        await page.setViewportSize(viewport);
        await page.waitForLoadState("networkidle");
        await page.waitForTimeout(1_000);
        await page.screenshot({ path: join(process.env.BEFORE_AFTER_OUT!, `${address.replace(/[^A-Za-z0-9]+/g, "-")}-${size}.png`), fullPage: true });
      }
    } finally {
      await h.stop();
    }
  });
}
