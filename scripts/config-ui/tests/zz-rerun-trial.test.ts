// Trial, never to be merged: on the trial branch it hangs on CI's first attempt,
// so the bun job ends without a result and the second attempt passes. Anywhere
// else it does nothing.
import { test } from "bun:test";

const trial = (process.env.GITHUB_HEAD_REF ?? "").endsWith("-rerun-live");

test("hangs on the first CI attempt of the trial branch only", () => {
  if (trial && process.env.GITHUB_RUN_ATTEMPT === "1") Bun.sleepSync(3_600_000);
});
