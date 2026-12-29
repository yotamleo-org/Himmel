import "./zod-jitless";
import { useEffect, useMemo, useState } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { FleetPage, useFleet } from "./Fleet";
import { RagEvalPage } from "./RagEval";
import { isRagEvalHash } from "./rag-eval-model";
import { Shell } from "./Shell";
import { consoleFromHash, fleetToken, sourceFromLocation } from "./stream";

const plainFetch = typeof window === "undefined" ? null : window.fetch;
if (plainFetch) window.fetch = (async (...args: Parameters<typeof fetch>) => {
  const r = await plainFetch(...args);
  if (r.status === 503) r.clone().json().then((j) => showNotReady(j?.error), () => {});
  showKeyStore(r.headers?.get("x-himmel-key-store"));
  return r;
}) as typeof fetch;
function showKeyStore(state: string | null | undefined) {
  const shown = state ? document.getElementById("key-store-unread") : null;
  if (state === "read") shown?.remove();
  if (state !== "unread" || shown) return;
  const el = document.createElement("div");
  el.id = "key-store-unread"; el.className = "run-error"; el.textContent = "The key store could not be read (locked or not there). Values held only there are not hidden on these pages. Check with himmel-secrets status.";
  el.setAttribute("role", "alert");
  document.body.prepend(el);
}
function showNotReady(text: unknown) {
  if (typeof text !== "string" || !text.startsWith("not ready yet") || document.getElementById("not-ready")) return;
  const el = document.createElement("div");
  el.id = "not-ready"; el.className = "run-error"; el.textContent = text;
  el.setAttribute("role", "alert");
  document.body.prepend(el);
}

function Root() {
  const [hash, setHash] = useState(location.hash);
  useEffect(() => {
    const on = () => setHash(location.hash);
    addEventListener("hashchange", on);
    return () => removeEventListener("hashchange", on);
  }, []);
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const fleet = useFleet(p.get("t"));
  const token = fleetToken(hash);
  const run = p.get("run");
  const source = useMemo(() => sourceFromLocation(hash), [run, p.get("t")]);
  return (
    <Shell token={p.get("t")} run={p.get("run")} fleet={fleet}>
      {token && isRagEvalHash(hash) ? <RagEvalPage token={token} />
        : token ? <FleetPage token={token} state={fleet} console={consoleFromHash(hash)} /> : <App key={hash} source={source} />}
    </Shell>
  );
}

createRoot(document.getElementById("root")!).render(<Root />);
