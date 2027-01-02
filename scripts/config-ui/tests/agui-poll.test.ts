import { test, expect } from "bun:test";
import { HEARTBEAT_URL, startPoll, type PollEnv } from "../agui-web/src/poll";

function page() {
  let clock = 0, hidden = false, focused = true;
  const timers = new Map<number, { at: number; run: () => void }>(), listeners = new Map<string, () => void>();
  const asked: { url: string; etag: string | null }[] = [];
  let next = 0, version = 1;
  const env: PollEnv = {
    fetch: async (url, init) => {
      const etag = (init.headers as Record<string, string>)["If-None-Match"] ?? null;
      asked.push({ url, etag });
      if (url === HEARTBEAT_URL) return new Response("{}");
      const tag = `W/"${version}"`;
      return etag === tag ? new Response(null, { status: 304, headers: { etag: tag } }) : new Response(JSON.stringify({ version }), { headers: { etag: tag } });
    },
    setTimeout: (run, ms) => { timers.set(++next, { at: clock + ms, run }); return next; },
    clearTimeout: (id) => { timers.delete(id as number); },
    now: () => clock,
    hidden: () => hidden,
    focused: () => focused,
    on: (event, run) => { listeners.set(event, run); return () => { listeners.delete(event); }; },
  };
  const settle = async () => { for (let i = 0; i < 10; i++) await new Promise((r) => setImmediate(r)); };
  const advance = async (ms: number) => {
    const end = clock + ms;
    for (;;) {
      const due = [...timers].filter(([, t]) => t.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      timers.delete(due[0]);
      clock = due[1].at;
      due[1].run();
      await settle();
    }
    clock = end;
  };
  const show = async (h: boolean) => { hidden = h; listeners.get("visibilitychange")?.(); await settle(); };
  return { env, asked, advance, settle, show, timers, listeners, focus: (f: boolean) => { focused = f; listeners.get(f ? "focus" : "blur")?.(); }, bump: () => { version++; } };
}
function watch(p: ReturnType<typeof page>) {
  const seen = { data: [] as unknown[], fresh: 0, errors: [] as string[] };
  const stop = startPoll({ url: "/api/agui/fleet", token: "t", onData: (d) => seen.data.push(d), onFresh: () => seen.fresh++, onError: (e) => seen.errors.push(e), describe: (s) => `status ${s}` }, p.env);
  return { seen, stop };
}
const polls = (p: ReturnType<typeof page>) => p.asked.filter((a) => a.url !== HEARTBEAT_URL);

test("a 304 is no change: the data stays, no error, and the next poll sends the ETag again", async () => {
  const p = page();
  const { seen } = watch(p);
  await p.settle();
  await p.advance(10_000);
  expect(seen.data).toEqual([{ version: 1 }]);
  expect(seen.errors).toEqual([]);
  expect(seen.fresh).toBe(2);
  expect(polls(p).map((a) => a.etag)).toEqual([null, 'W/"1"', 'W/"1"']);
  p.bump();
  await p.advance(5_000);
  expect(seen.data).toEqual([{ version: 1 }, { version: 2 }]);
});

test("a hidden tab only heartbeats, and showing it polls at once and re-arms the 5 s timer", async () => {
  const p = page();
  const { stop } = watch(p);
  await p.settle();
  await p.show(true);
  await p.advance(180_000);
  expect(polls(p).length).toBe(1);
  expect(p.asked.filter((a) => a.url === HEARTBEAT_URL).length).toBeGreaterThanOrEqual(2);
  await p.show(false);
  expect(polls(p).length).toBe(2);
  await p.advance(5_000);
  expect(polls(p).length).toBe(3);
  expect(p.timers.size).toBe(1);
  stop();
  expect(p.timers.size).toBe(0);
  expect(p.listeners.size).toBe(0);
});

test("a body the page could not apply is asked for again, not answered 304", async () => {
  const p = page();
  const errors: string[] = [];
  startPoll({ url: "/api/agui/fleet", token: "t", onData: () => { throw new Error("bad shape"); }, onFresh: () => {}, onError: (e) => errors.push(e), describe: (s) => `status ${s}` }, p.env);
  await p.settle();
  await p.advance(5_000);
  expect(polls(p).map((a) => a.etag)).toEqual([null, null]);
  expect(errors).toEqual(["bad shape", "bad shape"]);
});

test("after a failed poll the next one asks for the body, not a 304 that leaves the error up", async () => {
  const p = page();
  const real = p.env.fetch;
  let down = false;
  p.env.fetch = (url, init) => down ? Promise.resolve(new Response("{}", { status: 503 })) : real(url, init);
  const { seen } = watch(p);
  await p.settle();
  down = true;
  await p.advance(5_000);
  down = false;
  await p.advance(5_000);
  expect(seen.errors).toEqual(["status 503"]);
  expect(seen.data).toEqual([{ version: 1 }, { version: 1 }]);
});

test("13711: a poll that gets no answer ends after half a minute as an error, and the next one asks again", async () => {
  const p = page(), real = p.env.fetch, timeout = AbortSignal.timeout, limits: number[] = [], stop = new AbortController();
  AbortSignal.timeout = (ms) => { limits.push(ms); return stop.signal; };
  p.env.fetch = (_url, init) => new Promise((_, no) => init.signal?.addEventListener("abort", () => no(init.signal!.reason)));
  try {
    const { seen } = watch(p);
    await p.settle();
    await p.advance(29_000);
    expect([limits, seen.errors]).toEqual([[30_000], []]);
    stop.abort(new Error("no answer"));
    await p.settle();
    expect(seen.errors).toEqual(["no answer"]);
    p.env.fetch = real;
    await p.advance(5_000);
    expect(seen.data).toEqual([{ version: 1 }]);
  } finally { AbortSignal.timeout = timeout; }
});

test("13711: the page says that the server is silent 30 seconds after its last answer, while the read still waits", async () => {
  const p = page();
  const { seen, stop } = watch(p);
  await p.settle();
  p.env.fetch = () => new Promise(() => {});
  await p.advance(29_000);
  expect(seen.errors).toEqual([]);
  await p.advance(1_000);
  expect(seen.errors).toEqual(["the server does not answer"]);
  stop();

  const idle = page(), slow = watch(idle);
  await idle.settle();
  idle.focus(false);
  idle.env.fetch = () => new Promise(() => {});
  await idle.advance(59_000);
  expect(slow.seen.errors).toEqual([]);
  slow.stop();
  expect(p.timers.size).toBe(0);
});

test("a 200 and a 304 both date the data by the page's own clock and the age the server says", async () => {
  const p = page();
  let age = 1_000;
  p.env.fetch = async (_url, init) => {
    const headers = { etag: 'W/"1"', "x-himmel-age-ms": String(age) };
    return (init.headers as Record<string, string>)["If-None-Match"] ? new Response(null, { status: 304, headers }) : new Response("{}", { headers });
  };
  const got: unknown[] = [];
  startPoll({ url: "/api/agui/fleet", token: "t", onData: (_d, asOf) => got.push(asOf), onFresh: (asOf) => got.push(asOf), onError: () => {}, describe: (s) => `status ${s}` }, p.env);
  await p.settle();
  age = 2_000;
  await p.advance(5_000);
  expect(got).toEqual([-1_000, 3_000]);
});

test("a window shown without focus still polls at once", async () => {
  const p = page();
  watch(p);
  await p.settle();
  await p.show(true);
  p.focus(false);
  await p.show(false);
  expect(polls(p).length).toBe(2);
});

test("an unfocused or unused page polls slower", async () => {
  const p = page();
  watch(p);
  await p.settle();
  p.focus(false);
  await p.advance(25_000);
  expect(polls(p).length).toBe(1);
  await p.advance(10_000);
  expect(polls(p).length).toBe(2);
  p.focus(true);
  await p.settle();
  expect(polls(p).length).toBe(3);
  await p.advance(10 * 60_000);
  const before = polls(p).length;
  await p.advance(60_000);
  expect(polls(p).length - before).toBeLessThanOrEqual(2);
});
