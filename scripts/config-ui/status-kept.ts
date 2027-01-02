// The last answer of a slow view, kept on disk: a page without content gets it while the fresh one is being built, also right after the server started.
import { join } from "node:path";
import { gunzipSync, gzipSync } from "node:zlib";
import { readPrivateFile, writePrivateFile } from "./token-file";

const EVERY_MS = 60_000;
/** of: what the answer is about; another project, tracker or reader never gets it. times: the age of each source. took: how long it was built. */
export type Kept = { of: string; version: string; at: string; times: Record<string, string>; took: number; body: string };

/** hidden: the values that must not leave, as known now. A failed write or read keeps nothing and breaks nothing. */
export function keptStatus(home: string | undefined, now: () => number, hidden: () => string[], writes = true, view = "status") {
  const file = home ? join(home, `.himmel/state/ui-${view}-last`) : null;
  let wrote = -Infinity, wroteOf = "";
  return {
    write(k: Kept): void {
      if (!file || !writes || (k.of === wroteOf && Math.abs(now() - wrote) < EVERY_MS)) return;
      wrote = now();
      wroteOf = k.of;
      try { writePrivateFile(file, gzipSync(JSON.stringify(k)).toString("base64")); } catch (e) { console.error(`config-ui: the last answer of ${view} was not kept: ${(e as Error).message}`); }
    },
    read(of: string, version: string | undefined): Kept | null {
      if (!file) return null;
      try {
        const text = readPrivateFile(file, `last answer of ${view}`, "delete it");
        const k = text && JSON.parse(gunzipSync(Buffer.from(text, "base64")).toString()) as Kept;
        if (!k || k.of !== of || (version !== undefined && version !== k.version)) return null;
        return hidden().some((v) => k.body.includes(JSON.stringify(v).slice(1, -1))) ? null : k;
      } catch { return null; }
    },
  };
}
