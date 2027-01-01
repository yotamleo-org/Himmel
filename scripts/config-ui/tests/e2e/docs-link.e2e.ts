// Journey J2: the UI wears the docs site's tokens and its top bar links to the docs.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";
import { AREAS, computedToken, openArea, tokenValue } from "./nav-helper";

const SYSTEM_UI = /--font-ui:\s*(system-ui[^;]+);/.exec(readFileSync(join(__dirname, "../../public/tokens.css"), "utf8"))![1];
const plain = (fonts: string) => fonts.replace(/["']/g, "").replace(/\s*,\s*/g, ", ").trim();

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

async function open(page: import("@playwright/test").Page, scheme: "light" | "dark") {
  await page.emulateMedia({ colorScheme: scheme });
  h = await boot();
  await page.goto(`${h.url}&page=health`);
  await page.locator("#inventory .bhead").first().waitFor();
}

test("J2. the rail shows Docs linking to the public site, in a new tab, with no session token", async ({ page }) => {
  await open(page, "light");
  const docs = page.locator("#pages a", { hasText: "Docs" });
  await expect(docs).toHaveCount(1);
  await expect(docs).toHaveAttribute("href", "https://yotamleo-org.github.io/Himmel/");
  await expect(docs).toHaveAttribute("target", "_blank");
  await expect(docs).toHaveAttribute("rel", /noopener/);
  expect(await page.locator("#pages a").last().innerText()).toContain("Docs");
  for (const area of AREAS) { await openArea(page, area); await expect(docs).toBeVisible(); }
});

test("J2. the console reads the shared tokens: light and dark values, system fonts", async ({ page }) => {
  await page.addInitScript(() => {
    const w = window as unknown as { __csp: string[] };
    w.__csp = [];
    document.addEventListener("securitypolicyviolation", (e) => w.__csp.push(`${e.violatedDirective} ${e.blockedURI}`));
  });
  let fontAsks = 0;
  await page.route("**/fonts/*", (route) => { fontAsks++; return route.abort(); });
  await open(page, "light");
  const reads = async (values: Record<string, string>) => { for (const [name, from] of Object.entries(values)) expect(await computedToken(page, name), name).toBe(tokenValue(from)); };
  await reads({ "--bg": "--c-bg", "--panel": "--c-surface", "--ok": "--c-ok" });
  await page.evaluate(() => document.documentElement.setAttribute("data-theme", "light"));
  await reads({ "--bg": "--l-bg", "--panel": "--l-surface", "--ok": "--l-ship" });
  const fonts = await page.evaluate(() => getComputedStyle(document.querySelector(".w21-top .brand")!).fontFamily);
  expect(fonts).not.toMatch(/Plex/i);
  expect(plain(fonts).endsWith(`, ${plain(SYSTEM_UI)}`), fonts).toBe(true);
  expect(await page.locator(".w21-top .brand").innerText()).toMatch(/^himmel/);
  await page.evaluate(() => document.fonts.ready);
  expect(fontAsks, "the page asked for its own fonts, and got none").toBeGreaterThan(0);
  const text = await page.evaluate(() => { const r = document.createRange(); r.selectNodeContents(document.querySelector("#main h1")!); return { width: r.getBoundingClientRect().width, status: document.fonts.status }; });
  expect(text.width, "the heading still draws in a system font").toBeGreaterThan(20);
  expect(text.status).toBe("loaded");
  expect(await page.evaluate(() => (window as unknown as { __csp: string[] }).__csp)).toEqual([]);
});
