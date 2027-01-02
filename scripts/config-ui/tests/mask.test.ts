// Promise: a text is searched for secrets once as long as the known secrets stay the same, and again as soon as there is a new one.
import { expect, test } from "bun:test";
import { createMask } from "../mask";

test("the same text is searched once, and a new secret is hidden in texts that were searched before", () => {
  const secrets = ["alpha"], searched: string[] = [];
  const mask = createMask(() => secrets.length, (text) => { searched.push(text); return secrets.reduce((t, s) => t.replaceAll(s, "***"), text); });
  expect([mask("alpha beta"), mask("plain"), mask("alpha beta")]).toEqual(["*** beta", "plain", "*** beta"]);
  expect(searched).toEqual(["alpha beta", "plain"]);
  secrets.push("beta");
  expect(mask("alpha beta")).toBe("*** ***");
});
