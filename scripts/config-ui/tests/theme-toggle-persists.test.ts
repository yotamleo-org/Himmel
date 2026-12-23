// test-theme-toggle-persists (plan Q11, spec 5.10 RL5): a first load renders dark, and choosing light persists across
// a reload in the same browser. Both documents (app.js and the AG-UI Shell) apply the stored theme at load.
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import * as nav from "../public/nav.js";

const n = nav as any;
const browser = () => {
  const kept = new Map<string, string>();
  return { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => void kept.set(k, v) };
};
const load = (storage: unknown) => {
  const root = { dataset: {} as Record<string, string> };
  return { root, theme: n.applyTheme(root, n.storedTheme(storage)) };
};
const css = (f: string) => readFileSync(join(import.meta.dir, "../public", f), "utf8");

describe("test-theme-toggle-persists", () => {
  test("a first load renders dark: no stored choice, no data-theme, and dark is the stylesheet default", () => {
    const first = load(browser());
    expect(first.theme).toBe("dark");
    expect(first.root.dataset.theme).toBeUndefined();
    expect(css("tokens.css")).toMatch(/:root\[data-theme="light"\]/);
    expect(n.railMarkup({ token: "a", current: "config" })).toContain('data-theme-toggle aria-pressed="false"');
  });

  test("choosing light persists across a reload, and choosing dark again persists too", () => {
    const storage = browser();
    const first = load(storage);
    expect(n.toggleTheme(first.root, storage)).toBe("light");
    expect(first.root.dataset.theme).toBe("light");
    const reload = load(storage);
    expect(reload.theme).toBe("light");
    expect(reload.root.dataset.theme).toBe("light");
    expect(n.railMarkup({ token: "a", current: "config", theme: reload.theme })).toContain('aria-pressed="true"');
    n.toggleTheme(reload.root, storage);
    expect(load(storage).theme).toBe("dark");
  });

  test("a browser that refuses storage still loads dark and still toggles", () => {
    const refusing = { getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("denied"); } };
    const first = load(refusing);
    expect(first.theme).toBe("dark");
    expect(n.toggleTheme(first.root, refusing)).toBe("light");
    expect(load(null).theme).toBe("dark");
  });

  test("both documents apply the stored theme at load and wire the toggle", () => {
    const app = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8");
    const shell = readFileSync(join(import.meta.dir, "../agui-web/src/Shell.tsx"), "utf8");
    for (const src of [app, shell]) {
      expect(src).toMatch(/applyTheme\(document\.documentElement, storedTheme\(themeStore\)\)/);
      expect(src).toMatch(/toggleTheme\(document\.documentElement, themeStore\)/);
    }
  });
});
