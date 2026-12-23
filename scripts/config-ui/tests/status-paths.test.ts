import { expect, test } from "bun:test";
import { noPaths } from "../status-reader";

test("a path on an external Mac disk is shown as (file), and a route stays", () => {
  expect(noPaths("Read /Volumes/Disk/a/b.txt, then /api/status")).toBe("Read (file), then /api/status");
});
