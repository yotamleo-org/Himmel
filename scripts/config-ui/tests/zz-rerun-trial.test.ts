// Trial, never to be merged: hangs on CI's first attempt only, so the bun job
// ends without a result and the second attempt passes.
import { test } from "bun:test";

test("hangs on the first CI attempt only", () => {
  if (process.env.GITHUB_RUN_ATTEMPT === "1") Bun.sleepSync(3_600_000);
});
