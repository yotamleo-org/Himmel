import { expect, test } from "bun:test";
import { noPaths } from "../status-reader";

test("a path on an external Mac disk is shown as (file), and a route stays", () => {
  expect(noPaths("Read /Volumes/Disk/a/b.txt, then /api/status")).toBe("Read (file), then /api/status");
});

test("a path under /data is shown as (file), and a route ending in data stays", () => {
  expect(noPaths("Read /data/home/run/a.txt, then /api/data")).toBe("Read (file), then /api/data");
});

test("a disk name with a space is hidden with its path, and a route after a bare disk stays", () => {
  expect(noPaths("Read /Volumes/Backup SSD/Finance/payroll.pdf now")).toBe("Read (file) now");
  expect(noPaths("Open /Volumes/Disk then /api/status")).toBe("Open (file) then /api/status");
  expect(noPaths("Open /Volumes/Disk (/api/status) and /Volumes/Disk [/api/status]")).toBe("Open (file) (/api/status) and (file) [/api/status]");
});
