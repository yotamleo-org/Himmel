// Where events come from: a live run over AG-UI (SSE via @ag-ui/client), or the recorded fixture replayed
// with its own timing when the page is opened without a run id (a static preview needs no server).
import { HttpAgent } from "@ag-ui/client";
import fixture from "./fixture.json";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { STALE_LINK } from "../../public/nav.js";
import { makeStamper, turnEnded } from "./reducer";

export const AGUI_URL = (run: string) => `/api/agui/${encodeURIComponent(run)}`;
export const FLEET_URL = "/api/agui/fleet";
export { runHash, consoleHash, consoleFromHash } from "./fleet-model";

type Ev = { type: string; timestamp?: number; [k: string]: unknown };
export type Source = {
  live: boolean; run?: string;
  start: (onEvent: (e: Ev) => void, onFail: (msg: string) => void, onClose?: () => void) => () => void;
};

export function sourceFromLocation(hash: string, token: string): Source {
  const run = new URLSearchParams(hash.replace(/^#/, "")).get("run");
  return run ? live(run, token) : replay();
}

/** Where app.js keeps the key of the tab. */
const TAB_KEY = "himmel.fleet-token";
const keptKey = () => { try { return sessionStorage.getItem(TAB_KEY) ?? ""; } catch { return ""; } };
export const keepKey = (key: string) => { try { sessionStorage.setItem(TAB_KEY, key); } catch { return; } };
/** The key of a printed link leaves the address for the tab. An address without one: the key the tab has. */
export function takeKey(): string {
  const p = new URLSearchParams(location.hash.replace(/^#/, "")), key = p.get("t");
  if (!key) return keptKey();
  p.delete("t");
  keepKey(key);
  history.replaceState(null, "", location.pathname + (p.size ? `#${p}` : ""));
  return key;
}
/** The key for a tab that is logged in, "" for one that is not. */
export async function loginKey(): Promise<string> {
  try {
    const r = await fetch("/api/fleet-token", { cache: "no-store" });
    return r.ok ? (await r.json()).token : "";
  } catch { return ""; }
}

class RunStreamAgent extends HttpAgent {
  protected requestInit(): RequestInit {
    return { method: "GET", headers: { ...this.headers, Accept: "text/event-stream" }, signal: this.abortController.signal };
  }
}

function live(run: string, token: string): Source {
  return {
    live: true, run,
    start(onEvent, onFail, onClose) {
      const agent = new RunStreamAgent({ url: AGUI_URL(run), headers: { "X-Himmel-Token": token } });
      const input = { threadId: run, runId: run, messages: [], tools: [], context: [], state: {}, forwardedProps: {} };
      let ended = false;
      const stamp = makeStamper(Date.now);
      const sub = agent.run(input).subscribe({
        next: (e) => {
          ended = turnEnded(ended, e.type);
          onEvent(stamp(e as Ev));
        },
        error: (err: unknown) => onFail((err as { status?: number })?.status === 401 ? STALE_LINK : String((err as Error)?.message ?? err)),
        complete: () => { if (ended) onClose?.(); else onFail("the stream closed before the run finished"); },
      });
      return () => { sub.unsubscribe(); agent.abortController.abort(); };
    },
  };
}

const MAX_GAP = 1200;
function replay(): Source {
  return {
    live: false,
    start(onEvent) {
      const events = fixture as Ev[];
      let i = 0, timer: ReturnType<typeof setTimeout> | undefined;
      const step = () => {
        const e = events[i++];
        onEvent({ ...e, timestamp: Date.now() });
        const next = events[i];
        if (next) timer = setTimeout(step, Math.min(MAX_GAP, (next.timestamp ?? 0) - (e.timestamp ?? 0)));
      };
      timer = setTimeout(step, 300);
      return () => clearTimeout(timer);
    },
  };
}
