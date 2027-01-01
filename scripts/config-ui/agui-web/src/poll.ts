export const HEARTBEAT_URL = "/api/mode";
const FAST_MS = 5_000, SLOW_MS = 30_000, HIDDEN_MS = 60_000, IDLE_AFTER_MS = 5 * 60_000, READ_LIMIT_MS = 30_000, PAUSE_MS = 15_000;
const SILENT = "the server does not answer";

export type PollEnv = {
  fetch: (url: string, init: RequestInit) => Promise<Response>;
  setTimeout: (run: () => void, ms: number) => unknown;
  clearTimeout: (id: unknown) => void;
  now: () => number;
  hidden: () => boolean;
  focused: () => boolean;
  on: (event: "visibilitychange" | "focus" | "blur" | "pointerdown" | "keydown", run: () => void) => () => void;
};

const browser = (): PollEnv => ({
  fetch: (url, init) => fetch(url, init),
  setTimeout: (run, ms) => setTimeout(run, ms),
  clearTimeout: (id) => clearTimeout(id as ReturnType<typeof setTimeout>),
  now: Date.now,
  hidden: () => document.visibilityState === "hidden",
  focused: () => document.hasFocus(),
  on: (event, run) => {
    const target: EventTarget = event === "visibilitychange" ? document : window;
    target.addEventListener(event, run);
    return () => target.removeEventListener(event, run);
  },
});

export function startPoll<T>(o: {
  url: string; token: string; onData: (data: T, asOf?: number) => void; onFresh: (asOf?: number) => void; onError: (message: string) => void; describe: (status: number) => string;
}, env: PollEnv = browser()): () => void {
  let live = true, busy = false, etag: string | null = null, timer: unknown, silent: unknown, heard: number | null = null, used = env.now();
  const idle = () => !env.focused() || env.now() - used >= IDLE_AFTER_MS;
  const arm = () => {
    env.clearTimeout(timer);
    if (live) timer = env.setTimeout(tick, env.hidden() ? HIDDEN_MS : idle() ? SLOW_MS : FAST_MS);
  };
  const tick = async () => {
    if (busy || !live) return;
    busy = true;
    env.clearTimeout(timer);
    const headers = { "X-Himmel-Token": o.token }, signal = AbortSignal.timeout(READ_LIMIT_MS);
    try {
      if (env.hidden()) await env.fetch(HEARTBEAT_URL, { headers, cache: "no-store", signal });
      else {
        const gap = heard === null ? Infinity : env.now() - heard;
        if (gap < PAUSE_MS) silent = env.setTimeout(() => { if (live) o.onError(SILENT); }, READ_LIMIT_MS - gap);
        const r = await env.fetch(o.url, { headers: etag ? { ...headers, "If-None-Match": etag } : headers, cache: "no-store", signal });
        const age = r.headers.get("x-himmel-age-ms"), asOf = age === null ? undefined : env.now() - Number(age);
        if (r.status === 304) { if (live) o.onFresh(asOf); }
        else if (!r.ok) throw new Error(o.describe(r.status));
        else {
          const data = (await r.json()) as T;
          if (live) o.onData(data, asOf);
          etag = r.headers.get("etag");
        }
        heard = env.now();
      }
    } catch (e) { etag = null; if (live) o.onError((e as Error).name === "TimeoutError" ? SILENT : String((e as Error).message ?? e)); }
    env.clearTimeout(silent);
    busy = false;
    arm();
  };
  const wake = () => {
    if (env.hidden()) { if (!busy) arm(); return; }
    if (env.focused()) used = env.now();
    void tick();
  };
  const rest = () => { if (!busy) arm(); };
  const use = () => { const was = idle(); used = env.now(); if (was) wake(); };
  const off = [env.on("visibilitychange", wake), env.on("focus", wake), env.on("blur", rest), env.on("pointerdown", use), env.on("keydown", use)];
  void tick();
  return () => { live = false; env.clearTimeout(timer); env.clearTimeout(silent); for (const f of off) f(); };
}
