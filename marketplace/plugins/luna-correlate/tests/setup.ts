import { mkdtempSync, rmSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

const testCacheDir = mkdtempSync(join(tmpdir(), "luna-correlate-test-cache-"));
process.env.LUNA_CORRELATE_CACHE_DIR = testCacheDir;
process.on("exit", () => rmSync(testCacheDir, { recursive: true, force: true }));
