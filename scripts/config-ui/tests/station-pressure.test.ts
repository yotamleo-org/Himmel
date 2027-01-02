// Promise: the station pressure snapshot reads Linux PSI, meminfo and cgroup counters (OOM kills included) with zero subprocesses in under 5 ms, and degrades per field instead of failing.
import { test, expect } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readPressure } from "../health-sources";
import { readStationPressure,parsePsi, parseMeminfo, parseVmStat, parseSwapUsage, type Probes } from "../station-pressure";

const UROOT = "/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service";
const PSI = (some: string, full?: string) => `some avg10=${some} avg60=0.50 avg300=0.25 total=1000\n${full ? `full avg10=${full} avg60=0.10 avg300=0.05 total=500\n` : ""}`;
const EVENTS = (kill: number, group: number) => `low 0\nhigh 0\nmax 3\noom 1\noom_kill ${kill}\noom_group_kill ${group}\n`;
const MEMINFO = "MemTotal:       16000000 kB\nMemAvailable:    4000000 kB\nSwapTotal:       8000000 kB\nSwapFree:        6000000 kB\nDirty:               100 kB\nWriteback:            20 kB\n";

function cg(dir: string, cur: number, peak: number, swap: number, kill = 0, group = 0): Record<string, string> {
  return { [`${dir}/memory.current`]: `${cur}\n`, [`${dir}/memory.peak`]: `${peak}\n`, [`${dir}/memory.swap.current`]: `${swap}\n`, [`${dir}/memory.events`]: EVENTS(kill, group) };
}

function fakeLinux(files: Record<string, string>, dirs: Record<string, string[]>, extra: Partial<Probes> = {}): { probes: Partial<Probes>; reads: string[]; runs: string[] } {
  const reads: string[] = [], runs: string[] = [];
  const probes: Partial<Probes> = {
    platform: "linux", uid: 1000, home: "/home/u", now: () => 1_000_000,
    readText: (p) => { reads.push(p); return p in files ? files[p] : null; },
    listDir: (p) => dirs[p] ?? null,
    realPath: (p) => p,
    statFile: () => null,
    statFs: () => null,
    run: (c, a) => { runs.push([c, ...a].join(" ")); return null; },
    ...extra,
  };
  return { probes, reads, runs };
}

const LINUX_FILES = {
  "/proc/pressure/cpu": PSI("1.00"),
  "/proc/pressure/memory": PSI("2.00", "1.50"),
  "/proc/pressure/io": PSI("3.00", "2.50"),
  "/proc/meminfo": MEMINFO,
  "/proc/self/cgroup": `0::${UROOT.replace("/sys/fs/cgroup", "")}/app.slice/app-t3code.slice/app-t3code-agents.slice/x.scope\n`,
  ...cg(`${UROOT}/app.slice/app-com.google.Chrome-1.scope`, 100, 150, 10, 2, 1),
  ...cg(`${UROOT}/app.slice/app-google\\x2dchrome@abc.service`, 50, 60, 5, 1, 0),
  ...cg(`${UROOT}/session.slice/plasma-kwin_wayland.service`, 300, 400, 0),
  ...cg(`${UROOT}/app.slice/app-t3code.slice/app-t3code-agents.slice`, 900, 1200, 40, 4, 2),
};
const LINUX_DIRS = { [`${UROOT}/app.slice`]: ["app-com.google.Chrome-1.scope", "app-google\\x2dchrome@abc.service", "app-discord-9.scope", "app-t3code.slice"] };

test("parsePsi reads some and full lines and ignores junk", () => {
  expect(parsePsi(PSI("1.5", "0.5"))).toEqual({ some: { avg10: 1.5, avg60: 0.5, avg300: 0.25, total: 1000 }, full: { avg10: 0.5, avg60: 0.1, avg300: 0.05, total: 500 } });
  expect(parsePsi("garbage\n")).toBeNull();
  expect(parsePsi(null)).toBeNull();
});

test("parseMeminfo returns bytes for the fields it needs", () => {
  expect(parseMeminfo(MEMINFO)).toEqual({ totalBytes: 16000000 * 1024, availableBytes: 4000000 * 1024, swapTotalBytes: 8000000 * 1024, swapFreeBytes: 6000000 * 1024, dirtyBytes: 100 * 1024, writebackBytes: 20 * 1024 });
  expect(parseMeminfo("nothing")).toBeNull();
});

test("linux: PSI, meminfo and dynamic cgroups with OOM counters surface", () => {
  const { probes, runs } = fakeLinux(LINUX_FILES, LINUX_DIRS);
  const s = readStationPressure({}, probes) as any;
  expect(s.state).toBe("ok");
  expect(s.platform).toBe("linux");
  expect(s.psi.memory.full.avg10).toBe(1.5);
  expect(s.psi.cpu.some.avg10).toBe(1);
  expect(s.mem.availableBytes).toBe(4000000 * 1024);
  expect(s.cgroups.chrome).toMatchObject({ members: 2, currentBytes: 150, peakBytes: 210, swapBytes: 15, oomKill: 3, oomGroupKill: 1 });
  expect(s.cgroups.kwin).toMatchObject({ members: 1, currentBytes: 300, oomKill: 0, oomGroupKill: 0 });
  expect(s.cgroups.t3Agents).toMatchObject({ members: 1, currentBytes: 900, peakBytes: 1200, swapBytes: 40, oomKill: 4, oomGroupKill: 2 });
  expect(runs).toEqual([]);
});

test("linux: Chrome discovery picks only Chrome-shaped units and survives none", () => {
  const files = { ...LINUX_FILES };
  const { probes } = fakeLinux(files, { [`${UROOT}/app.slice`]: ["app-discord-9.scope"] });
  const s = readStationPressure({}, probes) as any;
  expect(s.cgroups.chrome).toBeNull();
});

test("linux: never touches smaps or himmel_tmp listings", () => {
  const listed: string[] = [];
  const { probes, reads } = fakeLinux(LINUX_FILES, LINUX_DIRS, { listDir: (p) => { listed.push(p); return LINUX_DIRS[p as keyof typeof LINUX_DIRS] ?? null; } });
  readStationPressure({}, probes);
  expect([...reads, ...listed].filter((p) => /smaps|himmel_tmp/.test(p))).toEqual([]);
});

test("linux: every missing source degrades alone and the snapshot stays ok", () => {
  const { probes } = fakeLinux({ "/proc/meminfo": MEMINFO }, {});
  const s = readStationPressure({}, probes) as any;
  expect(s.state).toBe("ok");
  expect(s.psi).toEqual({ cpu: null, memory: null, io: null });
  expect(s.cgroups).toEqual({ chrome: null, kwin: null, t3Agents: null });
  expect(s.mem.totalBytes).toBe(16000000 * 1024);
});

test("linux: nothing readable at all reports absent, not a throw", () => {
  const { probes } = fakeLinux({}, {});
  const s = readStationPressure({}, probes) as any;
  expect(s.state).toBe("absent");
  expect(typeof s.reason).toBe("string");
});

test("linux: a cgroup path that resolves outside the cgroup root is refused", () => {
  const { probes } = fakeLinux(LINUX_FILES, LINUX_DIRS, { realPath: (p) => (p.includes("kwin") ? "/etc/elsewhere" : p) });
  const s = readStationPressure({}, probes) as any;
  expect(s.cgroups.kwin).toBeNull();
  expect(s.cgroups.t3Agents).not.toBeNull();
});

test("linux: a group whose memory.events vanished reports null OOM counters, not zero", () => {
  const files = { ...LINUX_FILES };
  delete (files as Record<string, string>)[`${UROOT}/session.slice/plasma-kwin_wayland.service/memory.events`];
  const { probes } = fakeLinux(files, LINUX_DIRS);
  const s = readStationPressure({}, probes) as any;
  expect(s.cgroups.kwin).toMatchObject({ currentBytes: 300, oomKill: null, oomGroupKill: null });
});

test("linux: one member without memory.events makes the group OOM counters unknown, not partial", () => {
  const files = { ...LINUX_FILES };
  delete (files as Record<string, string>)[`${UROOT}/app.slice/app-google\\x2dchrome@abc.service/memory.events`];
  const { probes } = fakeLinux(files, LINUX_DIRS);
  const s = readStationPressure({}, probes) as any;
  expect(s.cgroups.chrome).toMatchObject({ members: 2, currentBytes: 150, oomKill: null, oomGroupKill: null });
});

test("files: an oversized tmp-reap record is never read", () => {
  const reads: string[] = [];
  const { probes } = fakeLinux({ ...LINUX_FILES, "/home/u/.himmel/state/tmp-reap-last.json": "{}" }, LINUX_DIRS, {
    statFile: (p) => (p.endsWith("tmp-reap-last.json") ? { size: 10_000_000, mtimeMs: 999_000 } : null),
    readText: (p) => { reads.push(p); return null; },
  });
  expect((readStationPressure({}, probes) as any).tmpReap).toEqual({ ageS: 1, data: null });
  expect(reads.some((p) => p.endsWith("tmp-reap-last.json"))).toBe(false);
});

test("darwin: failed vm probes keep the disk snapshot instead of going absent", () => {
  const probes = { ...fakeMac({ t: 30_000_000 }, []), cacheKey: "t4", run: () => null, statFs: (p: string) => (p === "/" ? { totalBytes: 10, freeBytes: 5 } : null) };
  const s = readStationPressure({}, probes) as any;
  expect(s.state).toBe("ok");
  expect(s.disk.root).toEqual({ totalBytes: 10, freeBytes: 5 });
});

test("files: stat sizes, statfs and the tmp-reap record are read through fixed paths", () => {
  const seen: string[] = [];
  const { probes } = fakeLinux({ ...LINUX_FILES, "/home/u/.himmel/state/tmp-reap-last.json": JSON.stringify({ reaped: 3, note: "ok", nested: { a: 1 } }) }, LINUX_DIRS, {
    statFile: (p) => { seen.push(p); return p.endsWith("cadence-ledger.jsonl") ? { size: 123, mtimeMs: 900_000 } : p.endsWith("tmp-reap-last.json") ? { size: 40, mtimeMs: 400_000 } : null; },
    statFs: (p) => (p === "/" ? { totalBytes: 1000, freeBytes: 250 } : null),
  });
  const s = readStationPressure({}, probes) as any;
  expect(s.disk.root).toEqual({ totalBytes: 1000, freeBytes: 250 });
  expect(s.disk.home).toBeNull();
  expect(s.files.ledger).toEqual({ sizeBytes: 123, ageS: 100 });
  expect(s.files.t3Db).toBeNull();
  expect(s.tmpReap).toEqual({ ageS: 600, data: { reaped: 3, note: "ok" } });
  expect(seen.some((p) => p.endsWith("/.himmel/cadence-ledger.jsonl"))).toBe(true);
});

test("files: an unparseable tmp-reap record keeps its age and drops the data", () => {
  const { probes } = fakeLinux({ ...LINUX_FILES, "/home/u/.himmel/state/tmp-reap-last.json": "{not json" }, LINUX_DIRS, { statFile: (p) => (p.endsWith("tmp-reap-last.json") ? { size: 9, mtimeMs: 999_000 } : null) });
  expect((readStationPressure({}, probes) as any).tmpReap).toEqual({ ageS: 1, data: null });
});

test("parseVmStat and parseSwapUsage read macOS output", () => {
  const vm = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free:                               1000.\nPages active:                             2000.\nPages inactive:                           3000.\nPages wired down:                         4000.\nPages occupied by compressor:             500.\n";
  expect(parseVmStat(vm)).toEqual({ freeBytes: 1000 * 16384, activeBytes: 2000 * 16384, inactiveBytes: 3000 * 16384, wiredBytes: 4000 * 16384, compressedBytes: 500 * 16384 });
  expect(parseVmStat("nope")).toBeNull();
  expect(parseSwapUsage("total = 2048.00M  used = 1024.50M  free = 1023.50M  (encrypted)")).toEqual({ totalBytes: 2048 * 1048576, usedBytes: 1024.5 * 1048576, freeBytes: 1023.5 * 1048576 });
  expect(parseSwapUsage("")).toBeNull();
});

const MAC_OUT: Record<string, string> = {
  "vm_stat": "Mach Virtual Memory Statistics: (page size of 4096 bytes)\nPages free: 10.\nPages active: 20.\nPages inactive: 30.\nPages wired down: 40.\nPages occupied by compressor: 5.\n",
  "sysctl -n kern.memorystatus_vm_pressure_level": "2\n",
  "sysctl -n vm.swapusage": "total = 1024.00M  used = 512.00M  free = 512.00M  (encrypted)\n",
  "sysctl -n hw.memsize": "17179869184\n",
};

function fakeMac(clock: { t: number }, runs: string[]): Partial<Probes> {
  return {
    platform: "darwin", uid: 501, home: "/Users/u", now: () => clock.t,
    readText: () => { throw new Error("darwin must not read /proc or /sys"); },
    listDir: () => { throw new Error("darwin must not list cgroups"); },
    realPath: (p) => p, statFile: () => null, statFs: () => null,
    run: (c, a) => { const k = [c, ...a].join(" "); runs.push(k); return MAC_OUT[k] ?? null; },
  };
}

test("darwin: vm_stat and sysctl feed the snapshot without touching /proc or /sys", () => {
  const runs: string[] = [];
  const s = readStationPressure({}, { ...fakeMac({ t: 5_000_000 }, runs), cacheKey: "t1" }) as any;
  expect(s.state).toBe("ok");
  expect(s.platform).toBe("darwin");
  expect(s.mac).toEqual({ pressureLevel: "warn", memTotalBytes: 17179869184, vm: { freeBytes: 40960, activeBytes: 81920, inactiveBytes: 122880, wiredBytes: 163840, compressedBytes: 20480 }, swap: { totalBytes: 1073741824, usedBytes: 536870912, freeBytes: 536870912 } });
  expect(s.psi).toBeUndefined();
  expect(s.cgroups).toBeUndefined();
});

test("darwin: subprocess results are cached within the TTL and refreshed after it", () => {
  const runs: string[] = [];
  const clock = { t: 10_000_000 };
  const probes = { ...fakeMac(clock, runs), cacheKey: "t2" };
  readStationPressure({}, probes);
  const first = runs.length;
  expect(first).toBe(4);
  clock.t += 1000;
  readStationPressure({}, probes);
  expect(runs.length).toBe(first);
  clock.t += 60_000;
  readStationPressure({}, probes);
  expect(runs.length).toBe(first * 2);
});

test("darwin: a failed probe leaves that field null and the rest intact", () => {
  const runs: string[] = [];
  const probes = { ...fakeMac({ t: 20_000_000 }, runs), cacheKey: "t3", run: (c: string, a: string[]) => (a.includes("vm.swapusage") ? null : MAC_OUT[[c, ...a].join(" ")] ?? null) };
  const s = readStationPressure({}, probes) as any;
  expect(s.mac.swap).toBeNull();
  expect(s.mac.pressureLevel).toBe("warn");
});

test("an unsupported platform is absent", () => {
  const s = readStationPressure({}, { platform: "freebsd" }) as any;
  expect(s.state).toBe("absent");
});

test("health-sources exposes the snapshot as a Section", () => {
  const s = readPressure({});
  expect(["ok", "absent"]).toContain(s.state);
  expect(s.platform ?? "absent").toBe(s.state === "ok" ? process.platform : "absent");
});

test.skipIf(process.platform !== "linux" || !existsSync("/proc/pressure/memory"))("live linux snapshot answers under 5 ms with zero subprocesses", () => {
  const runs: string[] = [];
  const real = readStationPressure({}, { run: (c, a) => { runs.push(c); return null; } }) as any;
  expect(real.state).toBe("ok");
  expect(real.psi.memory).not.toBeNull();
  expect(runs).toEqual([]);
  const times: number[] = [];
  for (let i = 0; i < 25; i++) { const t = performance.now(); readStationPressure({}); times.push(performance.now() - t); }
  times.sort((a, b) => a - b);
  expect(times[Math.floor(times.length / 2)]).toBeLessThan(5);
});

test("the newest row of the sampler gives the starts a second and the program pushed out most", () => {
  const dir = mkdtempSync(join(tmpdir(), "desk-"));
  const file = join(dir, "samples.jsonl");
  const { probes } = fakeLinux(LINUX_FILES, LINUX_DIRS);
  const desk = () => readStationPressure({ HIMMEL_CGROUP_SAMPLES: file }, probes).desk;
  expect(desk()).toBeNull();
  const starts = [{ unit: "u", name: "n", share: 1 }];
  const out = { name: "chat", mb: 2000, back_ms: 2300 };
  writeFileSync(file, `${JSON.stringify({ ts: "a", starts_per_s: 5 })}\n${JSON.stringify({ ts: "b", starts_per_s: 2300, starts, desktop_out: out })}\n`);
  expect(desk()).toEqual({ ts: "b", startsPerS: 2300, starts, pushedOut: out });
  rmSync(dir, { recursive: true });
});
