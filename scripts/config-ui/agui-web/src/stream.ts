// Where events come from: a live run over AG-UI (SSE via @ag-ui/client), or the recorded fixture replayed
// with its own timing when the page is opened without a run id (a static preview needs no server).
import { HttpAgent } from "@ag-ui/client";
import fixture from "./fixture.json";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { STALE_LINK } from "../../public/nav.js";
import { makeStamper, turnEnded } from "./reducer";

export const AGUI_URL = (run: string) => `/api/agui/${encodeURIComponent(run)}`;
export const FLEET_URL = "/api/agui/fleet";
export { runHash, consoleHash, consoleFromHash, fleetToken } from "./fleet-model";

type Ev = { type: string; timestamp?: number; [k: string]: unknown };
export type Source = {
  live: boolean; run?: string;
  start: (onEvent: (e: Ev) => void, onFail: (msg: string) => void, onClose?: () => void) => () => void;
};

export function sourceFromLocation(hash: string): Source {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const run = p.get("run");
  return run ? live(run, p.get("t") ?? "") : replay();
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
