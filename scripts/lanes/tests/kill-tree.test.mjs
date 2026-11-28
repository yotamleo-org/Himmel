// Coverage for scripts/lib/kill-tree.mjs: the shared process-TREE stop
// for the JS/TS side.
//
// THE POINT OF THIS SUITE: the defect it pins shipped because the only test
// that existed asserted the DIRECT child died. It did, on every platform --
// while its descendants kept running and holding the output pipes. So the
// cases below spawn a real grandchild that outlives its parent and assert the
// GRANDCHILD is gone.
//
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";
import { killTree, SPAWN_OWN_GROUP } from "../../lib/kill-tree.mjs";

function alive(pid) {
  try { process.kill(pid, 0); return true; } catch (e) { return e?.code === "EPERM"; }
}

async function spawnFixture({ ownGroup = true, parentTail = "sleep 300" } = {}) {
  const child = spawn("sh", ["-c", `sleep 300 & echo $!; ${parentTail}`], {
    ...(ownGroup ? SPAWN_OWN_GROUP : {}),
    stdio: ["ignore", "pipe", "ignore"],
  });
  try {
    const grandchild = await new Promise((resolve, reject) => {
      let buf = "";
      const t = setTimeout(() => reject(new Error("fixture never printed its grandchild pid")), 10_000);
      child.stdout.on("data", (d) => {
        buf += String(d);
        const m = buf.match(/(\d+)/);
        if (m) { clearTimeout(t); resolve(Number(m[1])); }
      });
      child.on("error", (e) => { clearTimeout(t); reject(e); });
    });
    return { child, grandchild };
  } catch (e) {
    hardCleanup({ child });
    throw e;
  }
}

function hardCleanup({ child, grandchild }) {
  for (const pid of [grandchild, child?.pid]) {
    if (!pid) continue;
    try { process.kill(pid, "SIGKILL"); } catch {}
  }
  if (child?.pid) { try { process.kill(-child.pid, "SIGKILL"); } catch {} }
}

test("POSIX: the whole group dies, grandchild included (the defect this ticket exists for)", async () => {
  const fx = await spawnFixture();
  try {
    assert.equal(alive(fx.grandchild), true, "fixture grandchild should be alive before the stop");
    const r = killTree(fx.child.pid, (s) => fx.child.kill(s));
    assert.equal(r.ok, true, `expected a clean stop, got ${r.detail}`);
    await sleep(1500);
    assert.equal(alive(fx.grandchild), false, "the GRANDCHILD survived -- signalling the direct pid only is the bug");
    assert.equal(alive(fx.child.pid), false, "the direct child survived");
  } finally {
    hardCleanup(fx);
  }
});

test("POSIX: a child spawned WITHOUT its own group still gets the direct signal (legacy callers keep working)", async () => {
  const fx = await spawnFixture({ ownGroup: false });
  try {
    const r = killTree(fx.child.pid, (s) => fx.child.kill(s));
    assert.equal(r.ok, true, `ESRCH on a groupless child must not be reported as a failure: ${r.detail}`);
    await sleep(1000);
    assert.equal(alive(fx.child.pid), false, "the direct child must die even with no group");
  } finally {
    hardCleanup(fx);
  }
});

test("POSIX: descendants are reaped even after the direct child has already exited (hole 2)", async () => {
  const fx = await spawnFixture({ parentTail: "exit 0" });
  try {
    await new Promise((r) => fx.child.on("exit", r));
    assert.notEqual(fx.child.exitCode, null, "fixture child should have exited on its own");
    assert.equal(alive(fx.grandchild), true, "the grandchild should outlive its parent shell");
    const r = killTree(fx.child.pid, (s) => fx.child.kill(s), { exited: true });
    assert.equal(r.ok, true, `expected a clean stop, got ${r.detail}`);
    await sleep(1500);
    assert.equal(alive(fx.grandchild), false, "an already-exited child must not skip reaping its descendants");
  } finally {
    hardCleanup(fx);
  }
});

test("a pid that does not exist is a no-op, not a thrown error", () => {
  const r = killTree(2147483646, () => { throw new Error("no such handle"); });
  assert.equal(r.ok, true, `a missing target must not be reported as a failure: ${r.detail}`);
});

test("SPAWN_OWN_GROUP asks for a dedicated process group", () => {
  assert.deepEqual(SPAWN_OWN_GROUP, { detached: true });
});
