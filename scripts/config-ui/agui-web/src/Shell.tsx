// the config chief's rail around the fleet and run pages, so / and /agui/ read as one app: the same rail markup
// (nav.js railMarkup) and the same identity header (render.js renderHeader, from GET /api/feed) the chief draws.
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { applyTheme, fleetDot, railMarkup, storedTheme, themeStorage, toggleTheme } from "../../public/nav.js";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { renderHeader } from "../../public/render.js";
import type { FleetState } from "./Fleet";
import { isRagEvalHash } from "./rag-eval-model";

const PROBING = '<span class="ver">himmel</span><span class="k">probing…</span>';
const themeStore = themeStorage();

export function Shell({ token, run, fleet, children }: { token: string | null; run: string | null; fleet: FleetState; children: ReactNode }) {
  const dot = fleetDot(fleet.fleet, fleet.error);
  const [sources, setSources] = useState<string[] | undefined>(undefined);
  useEffect(() => {
    if (!token) return;
    fetch("/api/sources", { headers: { "X-Himmel-Token": token } }).then((r) => r.json()).then((j) => setSources(Array.isArray(j.sources) ? j.sources : undefined)).catch(() => {});
  }, [token]);
  const [layers, setLayers] = useState<Record<string, boolean> | undefined>(undefined);
  useEffect(() => {
    if (!token) return;
    fetch("/api/layers", { headers: { "X-Himmel-Token": token } }).then((r) => (r.ok ? r.json() : undefined)).then(setLayers).catch(() => {});
  }, [token]);
  const [theme, setTheme] = useState<string>(() => storedTheme(themeStore));
  const refocusTheme = useRef(false);
  useLayoutEffect(() => { applyTheme(document.documentElement, storedTheme(themeStore)); }, []);
  useLayoutEffect(() => {
    if (!refocusTheme.current) return;
    refocusTheme.current = false;
    document.querySelector<HTMLElement>("#pages [data-theme-toggle]")?.focus();
  }, [theme]);
  const onRail = (e: { target: EventTarget }) => {
    if ((e.target as Element).closest?.("[data-theme-toggle]")) {
      refocusTheme.current = true;
      setTheme(toggleTheme(document.documentElement, themeStore));
    }
  };
  const [feed, setFeed] = useState<{ himmel?: unknown; generatedAt?: string; target?: { scope?: string } } | null>(null);
  useEffect(() => {
    if (!token) return;
    let live = true;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let started: number | undefined;
    const load = async () => {
      try {
        const r = await fetch("/api/feed", { headers: { "X-Himmel-Token": token } });
        if (!live) return;
        if (r.status === 202) {
          const j = await r.json().catch(() => ({}));
          if (!live) return;
          if (started !== undefined && j.startedAt !== started) return setFeed({});
          started = j.startedAt;
          timer = setTimeout(load, 1000);
        } else setFeed(r.ok ? await r.json() : {});
      } catch { if (live) setFeed({}); }
    };
    load();
    return () => { live = false; clearTimeout(timer); };
  }, [token]);
  const current = run ? "run" : isRagEvalHash(location.hash) ? null : "fleet";
  return (
    <div className="shell">
      <aside className="rail" aria-label="Regions">
        <div className="brand">himmel
          {token && <header className="top" id="top" dangerouslySetInnerHTML={{ __html: feed ? renderHeader(feed) : PROBING }} />}
          <small id="where">{token ? `${location.host} · ${feed ? feed.target?.scope ?? "?" : "?"} scope` : location.host}</small>
        </div>
        {token && <nav className="pages" id="pages" aria-label="Pages" onClick={onRail} dangerouslySetInnerHTML={{ __html: railMarkup({ here: "agui", token, current, run, sources, layers, theme, dots: { fleet: dot } }) }} />}
        {token && <nav className="nav" id="nav" />}
        {!token && <p className="rail-hint">Open the URL printed by <code>himmelctl ui</code> to reach Config, Health, Fleet and the other pages.</p>}
      </aside>
      <div className="pane">{children}</div>
    </div>
  );
}
