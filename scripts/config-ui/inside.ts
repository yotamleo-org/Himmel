// The one way from a name in a request to a file. The name is looked up among the entries of the folder, so no path is
// ever built from it, and the file must still lie inside the root when its links are followed.
import { readdir, realpath, stat } from "node:fs/promises";
import { join, sep } from "node:path";

export async function fileInside(root: string, names: string[], from = root): Promise<string | null> {
  try {
    let at = from;
    for (const name of names) {
      const entry = (await readdir(at)).find((e) => e === name);
      if (entry === undefined) return null;
      at = join(at, entry);
    }
    const real = await realpath(at);
    return real.startsWith((await realpath(root)) + sep) && (await stat(real)).isFile() ? real : null;
  } catch { return null; }
}
