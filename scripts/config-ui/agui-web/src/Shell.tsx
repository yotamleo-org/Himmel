// the config chief's rail around the fleet and run pages, so / and /agui/ read as one app: the same rail markup
// (nav.js railMarkup) and the same identity header (render.js renderHeader, from GET /api/feed) the chief draws.
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { applyTheme, barControls, drawIcons, fleetDot, openArea, railMarkup, scrollLinks, storedTheme, themeStorage, toggleTheme } from "../../public/nav.js";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { renderHeader } from "../../public/render.js";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { bellPanel, loadNeeds, openNotes, settingsPanel } from "../../public/status-notes.js";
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
    openArea(e.target);
  };
  const icons = useRef<SVGSVGElement>(null), tools = useRef<HTMLDivElement>(null), pop = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => { drawIcons(icons.current); }, []);
  useEffect(() => {
    if (!token) return;
    const bar = barControls({ icons: icons.current, tools: tools.current, pop: pop.current, storage: themeStore, here: "agui", token: () => token, notes: { openNotes, loadNeeds, bellPanel, settingsPanel } });
    return () => bar.stop();
  }, [token]);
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
  useLayoutEffect(() => { scrollLinks(document.querySelector("#pages .w21-links")); }, [token, current, layers, sources]);
  return (
    <>
      <svg className="w21-icons" id="w21-icons" aria-hidden="true" ref={icons} />
      <header className="w21-top">
        <div className="w21-sky"><svg viewBox="0 0 420 210" fill="none" stroke="currentColor" strokeWidth="1.5" aria-hidden="true"><path d="M10 210a200 200 0 0 1 400 0" opacity=".07" /><path d="M75 210a135 135 0 0 1 270 0" opacity=".11" /><path d="M140 210a70 70 0 0 1 140 0" opacity=".17" /></svg></div>
        <div className="brand"><span className="w21-sr">himmel</span>
          <svg className="w21-emblem" aria-hidden="true"><use href="#emblem" /></svg><svg className="w21-wordmark" aria-hidden="true"><use href="#wordmark" /></svg>
          <div className="w21-id">
            {token && <div className="top" id="top" dangerouslySetInnerHTML={{ __html: feed ? renderHeader(feed) : PROBING }} />}
            <small id="where">{token ? `${location.host} · ${feed ? feed.target?.scope ?? "?" : "?"} scope` : location.host}</small>
          </div>
        </div>
        {token && <nav className="pages" id="pages" aria-label="Pages" onClick={onRail} dangerouslySetInnerHTML={{ __html: railMarkup({ here: "agui", token, current, run, sources, layers, theme, dots: { fleet: dot } }) }} />}
        {token && <div className="w21-tools" id="w21-tools" ref={tools} />}
        {token && <div id="w21-pop" ref={pop} />}
        {!token && <p className="w21-hint">Open the URL printed by <code>himmelctl ui</code> to reach Config, Health, Fleet and the other pages.</p>}
      </header>
      <div className="shell">
        <nav className="nav" id="nav" aria-label="Sections" />
        <div className="pane">{children}</div>
      </div>
    </>
  );
}
