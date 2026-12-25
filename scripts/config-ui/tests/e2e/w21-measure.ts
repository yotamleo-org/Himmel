import type { Page } from "@playwright/test";

/** Sizes, fonts and colours of a w21 page. It reads the built mock-up and the console with the same code. */
export async function measure(page: Page) {
  const out: Record<string, object> = {};
  const view = async (name: string, ready: string) => {
    await page.locator(".seg button, .w21-seg button").filter({ hasText: new RegExp(`^${name}$`) }).first().click();
    await page.locator(ready).first().waitFor();
  };
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    await view("Live", ".grid, .w21-grid");
    const live = await page.evaluate(async () => {
      await document.fonts.ready;
      const one = (selector: string) => document.querySelector(selector)!;
      const shell = document.querySelector("#win") ?? document.body, css = getComputedStyle(shell);
      const pen = document.createElement("canvas").getContext("2d")!;
      pen.font = `100px ${css.fontFamily}`;
      return {
        bar: one(".w21-top, #win > .top").getBoundingClientRect().height,
        columns: getComputedStyle(one(".w21-grid, .grid")).gridTemplateColumns.split(" ").map(parseFloat),
        background: css.backgroundColor,
        text: { size: parseFloat(getComputedStyle(one(".w21-nm, .nm")).fontSize), sample: pen.measureText("Himmel Status 0123456789").width },
      };
    });
    await view("Waves", ".nd, .w21-nd");
    const waves = await page.evaluate(() => {
      const card = document.querySelector(".w21-nd, .nd")!, mono = getComputedStyle(card.querySelector(".w21-mono, .mono")!);
      const pen = document.createElement("canvas").getContext("2d")!;
      pen.font = `100px ${mono.fontFamily}`;
      const { width: across, height } = card.getBoundingClientRect();
      return { card: [across, height], mono: { size: parseFloat(mono.fontSize), sample: pen.measureText("Himmel Status 0123456789").width } };
    });
    await view("Workflow", ".wfs .st .sw, .w21-wfs .w21-st .w21-sw");
    const steps = await page.evaluate(() => [...document.querySelectorAll(".wfs .st .sw, .w21-wfs .w21-st .w21-sw")].map((e) => getComputedStyle(e).backgroundColor));
    out[width] = { ...live, ...waves, steps };
  }
  return out;
}
