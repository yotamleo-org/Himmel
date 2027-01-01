import "./zod-jitless";
import { useEffect, useMemo, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { FleetPage, useFleet } from "./Fleet";
import { RagEvalPage } from "./RagEval";
import { isRagEvalHash } from "./rag-eval-model";
import { Shell } from "./Shell";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { shareKey } from "../../public/nav.js";
import { consoleFromHash, keepKey, loginKey, sourceFromLocation, takeKey } from "./stream";

const plainFetch = typeof window === "undefined" ? null : window.fetch;
if (plainFetch) window.fetch = (async (...args: Parameters<typeof fetch>) => {
  const r = await plainFetch(...args);
  if (r.status === 503) r.clone().json().then((j) => showNotReady(j?.error), () => {});
  showKeyStore(r.headers?.get("x-himmel-key-store"));
  return r;
}) as typeof fetch;
function showKeyStore(state: string | null | undefined) {
  if (state !== "unread" || document.getElementById("key-store-unread")) return;
  const el = document.createElement("div");
  el.id = "key-store-unread"; el.className = "run-error"; el.textContent = "The key store or another secret source could not be read. Values held only there are not hidden on these pages. Check with himmel-secrets status, then reload this page.";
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
  const [key, setKey] = useState(takeKey);
  const [hash, setHash] = useState(location.hash);
  const held = useRef(key);
  held.current = key;
  useEffect(() => {
    const on = () => { setKey(takeKey() || held.current); setHash(location.hash); };
    addEventListener("hashchange", on);
    return () => removeEventListener("hashchange", on);
  }, []);
  useEffect(() => {
    const take = (k: string) => { if (!k || held.current) return; keepKey(k); setKey(k); };
    if (!held.current) loginKey().then(take);
    return shareKey(() => held.current, take);
  }, []);
  const run = new URLSearchParams(hash.replace(/^#/, "")).get("run");
  const fleet = useFleet(key || null);
  const token = run ? "" : key;
  const source = useMemo(() => sourceFromLocation(hash, key), [run, key]);
  return (
    <Shell token={key || null} run={run} fleet={fleet}>
      {token && isRagEvalHash(hash) ? <RagEvalPage token={token} />
        : token ? <FleetPage token={token} state={fleet} console={consoleFromHash(hash)} /> : <App key={`${key} ${hash}`} source={source} />}
    </Shell>
  );
}

createRoot(document.getElementById("root")!).render(<Root />);
