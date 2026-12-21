import { test, expect } from "@playwright/test";

test("passes", () => {});
test("is skipped", () => { test.skip(); });
test("fails as expected", () => { test.fail(); expect(1).toBe(2); });
test.describe("outer", () => {
  test.describe("inner", () => {
    test("nested passes", () => {});
  });
});
test("fails then passes", ({}, info) => { expect(info.retry).toBe(1); });
