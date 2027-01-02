// Promise: a product's sign that loads something from outside or is read aloud goes red here.
import { expect, test } from "bun:test";
import { logo } from "../public/logos.js";

test("a product's sign is inline, hidden from screen readers and loads nothing", () => {
  for (const name of ["Telegram", "GitHub", "Jira", "Obsidian", "Firecrawl", "Luna", "Codex"]) {
    expect(logo(name)).toMatch(/^<svg class="logo"[^>]* aria-hidden="true">/);
    expect(logo(name)).not.toMatch(/https?:|href|url\(/);
  }
});

test("a name without a sign gets none", () => expect(logo("Something else")).toBe(""));
