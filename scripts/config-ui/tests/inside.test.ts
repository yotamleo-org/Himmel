// Promise: a name from a request reaches a file only when it is an entry of the folder and the file, links followed, lies inside it.
import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileInside } from "../inside";

const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
function tree() {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "inside-"))), root = join(dir, "root");
  undo.push(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(root, "sub"), { recursive: true });
  mkdirSync(join(dir, "root-beside"));
  for (const f of ["secret.md", "root-beside/near.md", "root/own.md", "root/sub/deep.md"]) writeFileSync(join(dir, f), f);
  symlinkSync(join(dir, "secret.md"), join(root, "file-out.md"));
  symlinkSync(dir, join(root, "dir-out"));
  symlinkSync(join(dir, "root-beside"), join(root, "beside"));
  symlinkSync(join(root, "sub", "deep.md"), join(root, "alias.md"));
  symlinkSync(join(root, "loop"), join(root, "loop"));
  symlinkSync(root, join(dir, "linked-root"));
  return { dir, root };
}

test("an entry of the folder is found, also through a link that stays inside and through a linked root", async () => {
  const { dir, root } = tree(), deep = join(root, "sub", "deep.md");
  expect(await fileInside(root, ["own.md"])).toBe(join(root, "own.md"));
  expect(await fileInside(root, ["sub", "deep.md"])).toBe(deep);
  expect(await fileInside(root, ["alias.md"])).toBe(deep);
  expect(await fileInside(root, ["deep.md"], join(root, "sub"))).toBe(deep);
  expect(await fileInside(join(dir, "linked-root"), ["own.md"])).toBe(join(root, "own.md"));
});

test("nothing outside is reached: no link, no step up, no path in a name, no folder", async () => {
  const { dir, root } = tree();
  const tries = [["file-out.md"], ["dir-out", "secret.md"], ["dir-out", "root", "own.md", "x"], ["beside", "near.md"], ["loop"], ["..", "secret.md"], ["../secret.md"],
    ["sub", "..", "own.md"], ["sub/deep.md"], [join(dir, "secret.md")], ["own.md\0"], [".", "own.md"], ["", "own.md"], [""], [], ["sub"], ["own.md", "x"], ["nope.md"]];
  for (const names of tries) expect([names, await fileInside(root, names)]).toEqual([names, null]);
  expect(await fileInside(join(dir, "gone"), ["own.md"])).toBeNull();
  expect(await fileInside(root, ["secret.md"], dir)).toBeNull();
});
