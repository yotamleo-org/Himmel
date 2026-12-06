import "./zod-jitless";
import { useEffect, useMemo, useState } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { FleetPage, useFleet } from "./Fleet";
import { RagEvalPage } from "./RagEval";
import { isRagEvalHash } from "./rag-eval-model";
import { Shell } from "./Shell";
import { consoleFromHash, fleetToken, sourceFromLocation } from "./stream";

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
